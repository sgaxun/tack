package translate

import (
	"container/list"
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"sync"
	"time"
)

const (
	// DefaultCacheCapacity is the default maximum number of entries in TranslationCache.
	DefaultCacheCapacity = 512
	// DefaultCacheTTL is the default time-to-live for cached translations.
	DefaultCacheTTL = 30 * time.Minute
)

// CacheKey uniquely identifies a cached translation result.
type CacheKey struct {
	ServiceID      string
	Mode           ServiceMode
	Model          string
	PromptHash     string
	ResolvedSource string
	ResolvedTarget string
	NormalizedText string
}

// BuildCacheKey constructs a CacheKey for the given service, resolved language pair, and source text.
func BuildCacheKey(svc ServiceConfig, resolvedSource, resolvedTarget, text string) CacheKey {
	mode := svc.Mode
	if mode == "" && svc.Kind == KindOpenAI {
		mode = ModeTranslate
	}

	var promptHash string
	if svc.SystemPrompt != "" || svc.UserPrompt != "" {
		sum := sha256.Sum256([]byte(svc.SystemPrompt + "\x00" + svc.UserPrompt))
		promptHash = hex.EncodeToString(sum[:])
	}

	return CacheKey{
		ServiceID:      svc.ID,
		Mode:           mode,
		Model:          svc.Model,
		PromptHash:     promptHash,
		ResolvedSource: resolvedSource,
		ResolvedTarget: resolvedTarget,
		NormalizedText: strings.TrimSpace(text),
	}
}

type cacheEntry struct {
	key       CacheKey
	value     string
	expiresAt time.Time
}

type sfCall struct {
	wg  sync.WaitGroup
	val string
	err error
}

// TranslationCache is a thread-safe LRU cache with TTL and singleflight deduplication.
type TranslationCache struct {
	mu    sync.Mutex
	cap   int
	ttl   time.Duration
	now   func() time.Time
	items map[CacheKey]*list.Element
	order *list.List

	sfMu sync.Mutex
	sf   map[CacheKey]*sfCall
}

// NewTranslationCache creates a TranslationCache with the given capacity and TTL.
// Non-positive values fall back to DefaultCacheCapacity and DefaultCacheTTL.
func NewTranslationCache(capacity int, ttl time.Duration) *TranslationCache {
	if capacity <= 0 {
		capacity = DefaultCacheCapacity
	}
	if ttl <= 0 {
		ttl = DefaultCacheTTL
	}
	return &TranslationCache{
		cap:   capacity,
		ttl:   ttl,
		now:   time.Now,
		items: make(map[CacheKey]*list.Element, capacity),
		order: list.New(),
		sf:    make(map[CacheKey]*sfCall),
	}
}

// Get retrieves a cached translation for key, returning ("", false) on miss or expiration.
func (c *TranslationCache) Get(key CacheKey) (string, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()

	elem, ok := c.items[key]
	if !ok {
		return "", false
	}
	ent := elem.Value.(*cacheEntry)
	if c.ttl > 0 && !c.now().Before(ent.expiresAt) {
		c.order.Remove(elem)
		delete(c.items, key)
		return "", false
	}
	c.order.MoveToFront(elem)
	return ent.value, true
}

// Set inserts or updates a cached translation for key, evicting the least-recently-used entry if full.
func (c *TranslationCache) Set(key CacheKey, value string) {
	c.mu.Lock()
	defer c.mu.Unlock()

	exp := c.now().Add(c.ttl)
	if elem, ok := c.items[key]; ok {
		ent := elem.Value.(*cacheEntry)
		ent.value = value
		ent.expiresAt = exp
		c.order.MoveToFront(elem)
		return
	}

	if c.order.Len() >= c.cap {
		if back := c.order.Back(); back != nil {
			c.order.Remove(back)
			delete(c.items, back.Value.(*cacheEntry).key)
		}
	}

	ent := &cacheEntry{
		key:       key,
		value:     value,
		expiresAt: exp,
	}
	elem := c.order.PushFront(ent)
	c.items[key] = elem
}

// Len returns the number of entries currently in the cache.
func (c *TranslationCache) Len() int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.order.Len()
}

// Clear removes all entries from the cache.
func (c *TranslationCache) Clear() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.order.Init()
	clear(c.items)
}

// Do executes fn at most once for concurrent callers with the same key (singleflight),
// checks the cache first, and caches successful (err == nil) results.
func (c *TranslationCache) Do(key CacheKey, fn func() (string, error)) (val string, shared bool, err error) {
	if cached, ok := c.Get(key); ok {
		return cached, false, nil
	}

	c.sfMu.Lock()
	if call, ok := c.sf[key]; ok {
		c.sfMu.Unlock()
		call.wg.Wait()
		return call.val, true, call.err
	}
	call := &sfCall{}
	call.wg.Add(1)
	c.sf[key] = call
	c.sfMu.Unlock()

	val, err = fn()
	if err == nil {
		c.Set(key, val)
	}

	call.val = val
	call.err = err
	call.wg.Done()

	c.sfMu.Lock()
	delete(c.sf, key)
	c.sfMu.Unlock()

	return val, false, err
}
