import type { Locale, SiteCopy } from './types';
import { zhCopy } from './zh';
import { enCopy } from './en';

export type { Locale, SiteCopy };

export function getCopy(locale: Locale): SiteCopy {
  return locale === 'en' ? enCopy : zhCopy;
}

export function withBase(path: string): string {
  const base = import.meta.env.BASE_URL || '/';
  const normalizedBase = base.endsWith('/') ? base : `${base}/`;
  const cleanPath = path.replace(/^\/+/, '');
  return `${normalizedBase}${cleanPath}`;
}

export function alternateLocalePath(locale: Locale): string {
  return locale === 'zh' ? withBase('en/') : withBase('');
}
