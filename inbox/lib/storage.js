import { del, get, list, put } from '@vercel/blob';

export const storage = {
  async read(path) {
    const result = await get(path, { access: 'private', useCache: false });
    if (!result) return null;
    return { data: await new Response(result.stream).json(), etag: result.blob.etag };
  },
  write(path, data, options) {
    return put(path, JSON.stringify(data), {
      ...options, access: 'private', contentType: 'application/json', addRandomSuffix: false,
    });
  },
  remove(path, etag) {
    return del(path, { ifMatch: etag });
  },
  async page(cursor) {
    const result = await list({ prefix: 'reports/', cursor, limit: 20 });
    const items = await Promise.all(result.blobs.map(({ pathname }) => this.read(pathname)));
    return { reports: items.filter(Boolean).map(item => item.data), cursor: result.cursor ?? null };
  },
};
