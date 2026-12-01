import assert from 'node:assert/strict';
import { test } from 'node:test';
import { nativeHelp } from './help.js';
import { selectedMaterialGuide } from './shot-guide.js';
import { readFileSync } from 'node:fs';
import { toolCatalogue } from './concat-edit.mjs';

const assets = [
  {id:'photo',kind:'image'},
  {id:'video',kind:'video',hasAudio:true}
];
const project = {shots:[
  {id:'one',asset:'photo',duration:3000},
  {id:'two',asset:'video',duration:3000}
]};
const entry = (help,title) => help.entries.find(item=>item.title===title);

test('native whole-project teaching exposes implemented tools and labels pending engines',()=>{
  const help = nativeHelp(project,assets);
  for (const title of ['分割','变速','复制','倒放','定格','素材不透明度','蒙版','防抖',
    '调节','滤镜','基础锐化','音频分离和提取音乐','音频降噪','原声节拍标记',
    '人物抠像','主体抠像','色度抠像','智能裁剪']) {
    assert.equal(entry(help,title)?.available,true,title);
  }
  for (const title of ['AI 消除','画质提升和 AI 超清','人声分离','自动识别字幕','智能 HDR']) {
    assert.equal(entry(help,title)?.available,false,title);
    assert.ok(entry(help,title)?.reason,title);
  }
});

test('single-material teaching uses the selected instance and explicit native availability',()=>{
  const help = nativeHelp(project,assets,'two');
  assert.equal(help.label,'第 2 段视频');
  for (const title of ['抠像','智能裁剪','分割','变速','音频分离','倒放']) {
    assert.equal(entry(help,title)?.available,true,title);
    assert.ok(entry(help,title)?.prompt.includes('第 2 段视频'),title);
  }
  const photo = nativeHelp(project,assets,'one');
  for (const title of ['变速','音量','音频分离','倒放']) assert.equal(entry(photo,title),undefined,title);
  assert.equal(entry(photo,'抠像').available,true);
  assert.equal(selectedMaterialGuide(project,assets,'two',{native:false}).groups['合成']
    .find(item=>item[0]==='抠像')[5],undefined);
});

test('native teaching explains device-specific subject cutout support',()=>{
  const previous = globalThis.nousCutCapabilities;
  globalThis.nousCutCapabilities = {subjectCutout:false};
  try {
    const help = nativeHelp(project,assets);
    assert.equal(entry(help,'主体抠像').available,false);
    assert.match(entry(help,'主体抠像').reason,/iOS 17/);
    assert.equal(entry(help,'人物抠像').available,true);
    assert.equal(entry(help,'色度抠像').available,true);
  } finally { globalThis.nousCutCapabilities = previous; }
});

test('reference-project teaching follows replacement scope',()=>{
  const help = nativeHelp({...project,reference:{id:'source'},titles:[{id:'title',text:'原文'}]},assets);
  assert.equal(entry(help,'只换一张照片').available,true);
  assert.equal(entry(help,'替换模板文字').available,true);
  for (const title of ['分割','滤镜','人物抠像']) {
    assert.equal(entry(help,title).available,false,title);
    assert.match(entry(help,title).reason,/版式/,title);
  }
});

test('every native Concat editing operation has a concrete conversation example',()=>{
  const contract=JSON.parse(readFileSync(new URL('./concat-contract.json',import.meta.url)));
  const tools=toolCatalogue(contract);
  const help=nativeHelp(project,assets,undefined,tools);
  const covered=new Set(help.entries.flatMap(item=>item.tools??[]));
  const methods=new Set(['captions.transcribe','captions.place','speech.speak','clips.reverse','clips.freeze','clips.replace',
    'models.list','models.download','models.delete','shapes.list','catalogue.list','template.save',
    'audio.isolate','audio.separate','audio.beats','speech.clone','video.enhance','video.enhancePreview','models.vision','media.erase']);
  for (const tool of tools.filter(tool=>tool.op||methods.has(tool.method))) {
    assert.ok(covered.has(tool.function.name),'missing example for '+(tool.op??tool.method));
  }
  for (const item of help.entries) {
    assert.ok(item.prompt.length>10,item.title);
    assert.ok(!item.prompt.includes('{素材}'),item.title);
  }
  const selected=nativeHelp(project,assets,'two',tools);
  assert.match(entry(selected,'抠像').prompt,/第 2 段视频/);
  assert.match(entry(selected,'音量').prompt,/声音调小一点/);
  assert.equal(entry(selected,'新建时间线'),undefined);
  assert.deepEqual(entry(selected,'添加文字').tools,['concat_captions_place']);
  assert.match(entry(selected,'删除').prompt,/留在原来的时间位置/);
  const photo=nativeHelp(project,assets,'one',tools);
  for (const title of ['音量','静音','匀速变速','倒放','自动字幕','音频分离']) assert.equal(entry(photo,title),undefined,title);
  assert.match(entry(photo,'抠像').prompt,/第 1 段照片/);
});
