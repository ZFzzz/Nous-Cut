import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { link, readFile, readdir, realpath } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { createInterface } from 'node:readline';
import { cropTemplateSource, stripAudio } from './media.mjs';

async function withEngine(root, run) {
  const binary = process.env.CONCAT_ENGINE || (process.platform === 'darwin' ? '/Applications/Concat.app/Contents/MacOS/concat' : 'concat');
  const child = spawn(binary,['--mcp','headless'],{
    env:{...process.env,CONCAT_MCP_ROOTS:await realpath(root)},
    stdio:['pipe','pipe','ignore'],
    windowsHide:true,
    signal:AbortSignal.timeout(600000),
    killSignal:'SIGKILL'
  });
  const closed = new Promise(resolve => child.once('close',resolve));
  let unavailable = false;
  child.on('error',() => { unavailable = true; });
  child.stdin.on('error',() => {});
  const lines = createInterface({input:child.stdout});
  const replies = lines[Symbol.asyncIterator]();
  let id = 0;
  const send = request => child.stdin.write(JSON.stringify({jsonrpc:'2.0',...request})+'\n');
  async function request(method,params) {
    const requestId = ++id;
    send({id:requestId,method,params});
    while (true) {
      const line = await replies.next();
      if (line.done) break;
      const reply = JSON.parse(line.value);
      if (reply.id !== requestId) continue;
      if (reply.error || reply.result?.isError) throw new Error('原生引擎未能完成模板操作。');
      return reply.result;
    }
    throw new Error(unavailable ? '无法启动 Concat 原生引擎，请检查桌面版是否已安装。' : 'Concat 原生引擎连接已结束。');
  }

  try {
    await request('initialize',{protocolVersion:'2024-11-05',capabilities:{},clientInfo:{name:'Concat AI',version:'1.0'}});
    send({method:'notifications/initialized'});
    return await run(async (name,args) => {
      const result = await request('tools/call',{name,arguments:args});
      return result.structuredContent ?? JSON.parse(result.content[0].text);
    });
  } finally {
    child.stdin.end();
    lines.close();
    await closed;
  }
}

const fingerprint = bytes => createHash('sha256').update(bytes).digest('hex');

function titleClips(document) {
  const timeline = document.timelines?.find(item => item.id === document.activeTimelineId) ?? document.timelines?.[0];
  return (timeline?.clips ?? []).filter(clip => clip.kind === 'text' && typeof clip.text?.content === 'string')
    .sort((first,second) => first.start-second.start);
}

function replaceTitleContent(style, content) {
  const replacement = {...style,content};
  if (!style.runs?.length) return replacement;
  const before = [...style.content];
  const after = [...content];
  let prefix = 0;
  let suffix = 0;
  const common = Math.min(before.length,after.length);
  while (prefix < common && before[prefix] === after[prefix]) prefix++;
  while (suffix < common-prefix && before[before.length-1-suffix] === after[after.length-1-suffix]) suffix++;
  function position(index) {
    if (index <= prefix) return index;
    if (index >= before.length-suffix) return index + after.length - before.length;
    return prefix + Math.round((index-prefix) * (after.length-prefix-suffix) / (before.length-prefix-suffix));
  }
  replacement.runs = style.runs.map(run => ({...run,start:position(run.start),end:position(run.end)}))
    .filter(run => run.start < run.end);
  return replacement;
}

export async function listTemplates(root) {
  const library = await withEngine(root,call => call('template_list',{}));
  const templates = [];
  for (const template of library) {
    if (!template.slots.length || template.slots.length > 60 || template.slots.some(slot => !['image','video'].includes(slot.kind))) continue;
    const bytes = await readFile(join(template.path,'template.json')).catch(() => null);
    if (!bytes) continue;
    const document = JSON.parse(bytes);
    // Keep audio in the locked tracks when the user replaces a visual source.
    if (document.media?.some(media => media.placeholder && media.hasAudio)) continue;
    const titles = titleClips(document).map(({id,name,start,text}) => ({id,label:name,start,text:text.content}));
    templates.push({...template,titles,fingerprint:fingerprint(bytes)});
  }
  return templates;
}

export async function renderTemplate(template, project, assets, work, output, spec) {
  if (!template) throw new Error('本地草稿缺少原工程模板。');
  const manifest = await readFile(join(template.path,'template.json')).catch(() => null);
  if (!manifest || fingerprint(manifest) !== template.fingerprint) {
    throw new Error('模板已更新或移走，请在模板库重新选择。');
  }
  const files = new Map();
  const fills = [];
  for (const shot of project.shots) {
    const asset = assets.get(shot.asset);
    if (shot.crop) {
      const file = join(work,'crop-'+fills.length+(asset.kind === 'image' ? '.png' : '.mp4'));
      await cropTemplateSource(asset,shot.crop,file);
      fills.push({mediaId:shot.id,file});
      continue;
    }
    if (!files.has(asset.id)) {
      let file = asset.path;
      if (asset.kind === 'image') {
        file = join(work,asset.id+'.'+asset.imageExtension);
        await link(asset.path,file);
      } else if (asset.audio) {
        file = join(work,asset.id+'.mp4');
        await stripAudio(asset.path,file);
      }
      files.set(asset.id,file);
    }
    fills.push({mediaId:shot.id,file:files.get(asset.id)});
  }
  await withEngine(dirname(work),async call => {
    await call('template_instantiate',{template:template.path,location:work,name:'Concat Preview',fills});
    const drafts = (await readdir(work,{withFileTypes:true})).filter(entry => entry.isDirectory());
    if (drafts.length !== 1) throw new Error('原生引擎未生成唯一的模板工程。');
    const path = join(work,drafts[0].name);
    const styles = new Map(titleClips(JSON.parse(manifest)).map(clip => [clip.id,clip.text]));
    for (const {id,text} of project.titles ?? []) {
      const style = styles.get(id);
      if (!style) throw new Error('模板中的文字层已失效，请重新选择模板。');
      if (text !== style.content) await call('clip_update',{path,clipId:id,patch:{text:replaceTitleContent(style,text)}});
    }
    const document = JSON.parse(manifest);
    const timeline = document.timelines?.find(timeline => timeline.id === document.activeTimelineId) ?? document.timelines?.[0];
    const hdrMaster = Boolean(spec && /hlg|pq/i.test(String(timeline?.colorSpace)));
    const options = spec ? {width:spec.width,height:spec.height,rateNum:spec.fps,rateDen:1,crf:16,
      ...(hdrMaster ? {hdr:true,codec:'hevc',tenBit:true} : {})} : {};
    const job = await call('export_start',{path,output,...options});
    const result = await call('export_wait',{job:job.job,timeoutSeconds:540});
    if (result.state !== 'done') throw new Error('原生引擎未能完成模板导出。');
  });
}
