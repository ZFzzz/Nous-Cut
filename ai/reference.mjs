import { lookup } from 'node:dns/promises';
import { request } from 'node:https';
import { BlockList } from 'node:net';
import { Transform } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { createWriteStream } from 'node:fs';

export const mediaLimit = 160 * 1024 * 1024;
export function byteLimit(max) {
  let bytes = 0;
  return new Transform({transform(chunk, encoding, done) {
    bytes += chunk.length;
    done(bytes > max ? Object.assign(new Error('文件超过允许大小。'),{status:413}) : null,chunk);
  }});
}

const blocked = new BlockList();
for (const [address,bits] of [['0.0.0.0',8],['10.0.0.0',8],['100.64.0.0',10],['127.0.0.0',8],
  ['169.254.0.0',16],['172.16.0.0',12],['192.0.0.0',24],['192.0.2.0',24],['192.168.0.0',16],
  ['198.18.0.0',15],['198.51.100.0',24],['203.0.113.0',24],['224.0.0.0',3]]) blocked.addSubnet(address,bits);
const ipv6 = new BlockList();
ipv6.addSubnet('2000::',3,'ipv6');
for (const [address,bits] of [['2001::',23],['2001:db8::',32],['2002::',16]]) blocked.addSubnet(address,bits,'ipv6');

function isXiaohongshuNote(url) {
  return url.hostname === 'www.xiaohongshu.com' &&
    /^\/(?:explore|discovery\/item)\/[a-f\d]{24}\/?$/i.test(url.pathname);
}

function openXiaohongshu(message, noteURL) {
  return Object.assign(new Error(message),{action:'open-xiaohongshu',noteURL});
}

async function open(value, signal, redirects = 0, noteURL) {
  const url = new URL(value);
  if (redirects > 4 || url.protocol !== 'https:' || url.port || url.username || url.password) {
    throw new Error('请提供公开的 HTTPS 视频链接。');
  }
  if (isXiaohongshuNote(url)) noteURL = url.href;
  const hostname = url.hostname.replace(/^\[|\]$/g,'');
  const addresses = await lookup(hostname,{all:true});
  const publicAddress = ({address,family}) => family === 4 ? !blocked.check(address) :
    ipv6.check(address,'ipv6') && !blocked.check(address,'ipv6');
  if (!addresses.length || addresses.some(address => !publicAddress(address))) throw new Error('请输入公开的视频链接。');
  const resolved = addresses[0];
  const response = await new Promise((resolve,reject) => {
    const connection = request(url,{agent:false,family:resolved.family,signal,
      headers:{accept:'video/*,text/html,application/octet-stream'},
      lookup(_host,options,done) {
        if (options.all) done(null,[resolved]);
        else done(null,resolved.address,resolved.family);
      }},resolve);
    connection.once('error',reject);
    connection.end();
  });
  if ([301,302,303,307,308].includes(response.statusCode) && response.headers.location) {
    response.destroy();
    return open(new URL(response.headers.location,url),signal,redirects+1,noteURL);
  }
  if (url.hostname === 'www.xiaohongshu.com' && (/^\/login\/?$/.test(url.pathname) ||
      (isXiaohongshuNote(url) && [401,403].includes(response.statusCode)))) {
    response.destroy();
    throw openXiaohongshu('请在小红书打开这条笔记，按页面提示登录。',noteURL);
  }
  if (response.statusCode !== 200) {
    response.destroy();
    throw new Error('此链接的视频无法直接读取，请上传参考视频。');
  }
  return {url,response,noteURL};
}

function videoMetadata(html) {
  for (const tag of html.matchAll(/<meta\b[^>]*>/gi)) {
    const fields = Object.fromEntries([...tag[0].matchAll(/([\w:-]+)\s*=\s*(["'])(.*?)\2/gs)]
      .map(([,key,,value]) => [key.toLowerCase(),value]));
    if (['og:video:secure_url','og:video:url','og:video','twitter:player:stream'].includes(fields.property ?? fields.name) && fields.content) {
      return fields.content.replaceAll('&amp;','&').replaceAll('&#38;','&');
    }
  }
}

export async function fetchReference(link, path, signal) {
  let {url,response,noteURL} = await open(link,signal);
  if (response.headers['content-type']?.includes('text/html')) {
    let html = '';
    try {
      for await (const chunk of response) {
        html += chunk.toString('utf8');
        if (html.length > 1024*1024) break;
      }
    } finally { response.destroy(); }
    const video = videoMetadata(html);
    if (!video && isXiaohongshuNote(url)) {
      throw openXiaohongshu('请在小红书打开这条笔记，按页面提示登录。',noteURL);
    }
    if (!video) throw new Error('这条分享链接没有可读取的视频。可以从相册上传参考视频。');
    ({response} = await open(new URL(video,url),signal));
  }
  const type = response.headers['content-type'] ?? '';
  if (!type.startsWith('video/') && !type.startsWith('application/octet-stream')) {
    response.destroy();
    throw new Error('链接未返回视频，可以直接上传参考视频。');
  }
  await pipeline(response,byteLimit(mediaLimit),createWriteStream(path,{mode:0o600}));
}
