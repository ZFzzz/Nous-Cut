import { execFile } from 'node:child_process';
import { writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

const exec = promisify(execFile);
const source = fileURLToPath(new URL('./captions.m',import.meta.url));

export async function captionFiles(project,work) {
  const captions = project.shots.map(shot => shot.caption || '');
  if (!captions.some(Boolean)) return [];
  const manifest = join(work,'captions.json');
  const renderer = join(work,'render-captions');
  await writeFile(manifest,JSON.stringify({...project.canvas,captions}));
  try {
    await exec('/usr/bin/clang',['-fobjc-arc','-framework','Foundation','-framework','CoreGraphics',
      '-framework','CoreText','-framework','ImageIO',source,'-o',renderer],{timeout:30000});
    await exec(renderer,[manifest,work],{timeout:30000});
  } catch (error) {
    console.error('字幕渲染失败',error.stderr?.slice(-1600) || error.message);
    throw new Error('后台无法生成字幕。可在页面上点「预览」重试。');
  }
  return captions.map((text,index) => text ? join(work,'caption-' + index + '.png') : null);
}
