export function douyinLink(value) {
  try {
    const url = new URL(value);
    if (url.protocol !== 'https:' || url.port || url.username || url.password) return;
    if (url.hostname === 'v.douyin.com' && /^\/[a-z\d_-]+\/?$/i.test(url.pathname)) return url.href;
    if (!['douyin.com','www.douyin.com','m.douyin.com','www.iesdouyin.com','iesdouyin.com'].includes(url.hostname)) return;
    if (/^\/(?:share\/)?video\/\d+\/?$/.test(url.pathname) || /^\d+$/.test(url.searchParams.get('modal_id') ?? '')) {
      return url.href;
    }
  } catch { /* The pasted text is not a valid URL. */ }
}
