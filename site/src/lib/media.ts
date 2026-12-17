import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { withBase } from '../i18n';

export interface ResolvedMedia {
  kind: 'video' | 'image';
  src: string;
  ext: string;
}

const MEDIA_PRIORITY = ['mp4', 'webm', 'gif', 'webp', 'jpg', 'jpeg', 'png'] as const;
const VIDEO_EXTS = new Set(['mp4', 'webm']);

function getMediaDir(): string {
  const fromModule = fileURLToPath(new URL('../../public/media', import.meta.url));
  if (fs.existsSync(fromModule)) return fromModule;
  return path.resolve(process.cwd(), 'public/media');
}

export function resolveMedia(name: string): ResolvedMedia | null {
  const dir = getMediaDir();
  if (!fs.existsSync(dir)) return null;

  for (const ext of MEDIA_PRIORITY) {
    const candidate = path.join(dir, `${name}.${ext}`);
    if (fs.existsSync(candidate)) {
      return {
        kind: VIDEO_EXTS.has(ext) ? 'video' : 'image',
        src: withBase(`media/${name}.${ext}`),
        ext,
      };
    }
  }
  return null;
}
