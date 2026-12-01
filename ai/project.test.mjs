import assert from 'node:assert/strict';
import { test } from 'node:test';
import { applyReplacements, modelProject } from './project.mjs';

const project = {
  template:{id:'template',name:'Wedding'},
  canvas:{width:1280,height:720},
  music:{asset:'sound',volume:25},
  shots:[
    {id:'left',label:'左侧照片',asset:null,duration:1800,start:500,caption:'Wedding',offset:500},
    {id:'right',label:'右侧照片',asset:'other',duration:1800,start:500}
  ]
};
const assets = new Map([
  ['photo',{id:'photo',kind:'image'}],
  ['sound',{id:'sound',kind:'audio'}]
]);
const call = (args,name='replace_asset') => ({type:'function',function:{name,arguments:JSON.stringify(args)}});
const valid = call({slot_id:'left',asset_id:'photo'});

test('only a slot’s asset binding changes after validation',() => {
  const before = structuredClone(project);
  const result = applyReplacements(project,assets,[valid]);
  const expected = structuredClone(before);
  expected.shots[0].asset = 'photo';
  assert.deepEqual(result,expected);
  assert.deepEqual(project,before);
  assert.deepEqual(Object.keys(modelProject(project)),['mode','slots']);
});

test('one invalid call rejects the entire replacement batch',() => {
  const before = structuredClone(project);
  const invalid = [
    call({asset:'sound'},'set_music'),
    call({slot_id:'right',asset_id:'photo',caption:'New title'}),
    call({slot_id:'right',asset_id:'sound'}),
    call({slot_id:'right',asset_id:'unknown'}),
    call({slot_id:'unknown',asset_id:'photo'}),
    {type:'function',function:{name:'replace_asset',arguments:'{'}},
    valid
  ];
  for (const action of invalid) {
    assert.throws(() => applyReplacements(project,assets,[valid,action]));
    assert.deepEqual(project,before);
  }
});

test('title changes preserve the template and are validated with photo changes',() => {
  const titled = {...structuredClone(project),titles:[{id:'intro',label:'片头',start:1.5,text:'旧标题'}]};
  const change = call({title_id:'intro',text:'新标题\n第二行'},'replace_text');
  const updated = applyReplacements(titled,assets,[valid,change]);
  const expected = structuredClone(titled);
  expected.shots[0].asset = 'photo';
  expected.titles[0].text = '新标题\n第二行';
  assert.deepEqual(updated,expected);
  assert.equal(titled.titles[0].text,'旧标题');
  assert.deepEqual(modelProject(titled).titles,titled.titles);
  for (const invalid of [
    call({title_id:'missing',text:'越界'},'replace_text'),
    call({title_id:'intro',text:'越界',start:0},'replace_text'),
    call({title_id:'intro',text:'长'.repeat(501)},'replace_text'),
    call({title_id:'intro',text:'重复'},'replace_text')
  ]) assert.throws(() => applyReplacements(titled,assets,[change,invalid]));
  assert.throws(() => applyReplacements(project,assets,[change]));
});

test('selected-shot edits use the timeline instance and validate the whole batch',async () => {
  const {checkShotScope} = await import('./project.mjs');
  const project = {shots:[{id:'first',asset:'same'},{id:'second',asset:'same'}]};
  const call = (name,args) => ({function:{name,arguments:JSON.stringify(args)}});
  const allowed = call('edit_shot',{shot_id:'second',volume:40});
  assert.doesNotThrow(() => checkShotScope(project,'second',[allowed]));
  assert.throws(() => checkShotScope(project,'second',[allowed,call('edit_shot',{shot_id:'first',volume:40})]));
  assert.throws(() => checkShotScope(project,'second',[call('set_music',{asset:''})]));
  assert.throws(() => checkShotScope(project,'missing'));
  assert.doesNotThrow(() => checkShotScope(project,'second',[call('replace_asset',{slot_id:'second',asset_id:'new'})]));
  assert.doesNotThrow(() => checkShotScope(project,undefined,[call('set_music',{asset:''})]));
});
