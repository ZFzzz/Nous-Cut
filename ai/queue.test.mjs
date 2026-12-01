import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

const exec = promisify(execFile);
const newId = () => randomBytes(16).toString('hex');
const tool = (name,args) => ({type:'function',function:{name,arguments:JSON.stringify(args)}});

async function waitFor(read) {
  for (let attempt = 0; attempt < 300; attempt++) {
    const value = await read();
    if (value) return value;
    await delay(100);
  }
  throw new Error('Timed out waiting for the editing queue.');
}

test('background queue preserves the draft until trial approval and supports clarification and cancellation',
  {timeout:45000,skip:process.platform !== 'darwin'}, async () => {
    const work = await mkdtemp(join(tmpdir(),'nous-cut-queue-test-'));
    const seen = [];
    const gated = new Map();
    const mock = createServer(async (request,response) => {
      const chunks = [];
      for await (const chunk of request) chunks.push(chunk);
      const body = JSON.parse(Buffer.concat(chunks));
      const instruction = JSON.parse(body.messages.at(-1).content);
      const {request:text,project,assets} = instruction;
      seen.push(text);
      if (gated.has(text)) await gated.get(text).promise;
      const calls = [];
      if (text === '创建短片') calls.push(tool('build_sequence',{ratio:'9:16',
        shots:[{asset:assets[0].id,duration:.5,caption:'后台字幕验证'}]}));
      if (text === '字幕改好了') calls.push(tool('edit_shot',{shot_id:project.shots[0].id,caption:text}));
      if (text === '选哪个镜头') calls.push(tool('ask_user',{question:'请选择镜头',options:[{label:'第一个',shot_id:project.shots[0].id}]}));
      if (text.startsWith('选哪个镜头\n')) calls.push(tool('edit_shot',{shot_id:project.shots[0].id,volume:50}));
      if (text === '替换素材') calls.push(tool('replace_asset',{slot_id:project.slots[0].id,asset_id:assets[0].id}));
      response.end(JSON.stringify({choices:[{message:{content:'收到：' + text,tool_calls:calls}}]}));
    }).listen(0,'127.0.0.1');
    await once(mock,'listening');
    const endpoint = 'http://127.0.0.1:' + mock.address().port + '/v1';
    const server = spawn(process.execPath,[fileURLToPath(new URL('./server.mjs',import.meta.url))],
      {env:{...process.env,CONCAT_AI_PORT:'0',CONCAT_DRAFT_ROOT:work},stdio:['ignore','pipe','inherit']});
    try {
      const [line] = await once(server.stdout,'data');
      const base = String(line).trim().split(' ').at(-1);
      let cookie;
      async function api(path,data,status = 200) {
        const headers = {'x-concat':'1'};
        if (cookie) headers.cookie = cookie;
        if (data) headers['content-type'] = Buffer.isBuffer(data) ? 'application/octet-stream' : 'application/json';
        const response = await fetch(base + '/api/' + path,{headers,method:data ? 'POST' : 'GET',
          body:Buffer.isBuffer(data) ? data : data ? JSON.stringify(data) : undefined});
        cookie ||= response.headers.get('set-cookie')?.split(';')[0];
        const value = await response.json();
        assert.equal(response.status,status,JSON.stringify(value));
        return value.state ?? value;
      }
      await api('state');
      await api('config',{endpoint,edit:'mock'});
      const photo = await readFile(new URL('../studio-media/portrait.jpg',import.meta.url));
      const first = await api('upload?name=photo.jpg',photo);
      let draftId = first.draft.id;
      const submit = (text,id = newId()) => api('chat',{draftId,id,text},202);
      const jobAction = (id,action,text,revision = 0,code = 200) => api('chat/queue',{draftId,id,revision,action,text},code);
      const initial = newId();
      gated.set('创建短片',Promise.withResolvers());
      await submit('创建短片',initial);
      await waitFor(() => seen.includes('创建短片'));
      await jobAction(initial,'delete',undefined,0,409);
      const edit = newId(), remove = newId(), next = newId();
      await submit('字幕原指令',edit);
      await submit('要删除的指令',remove);
      await submit('插队确认',next);
      await jobAction(edit,'edit','字幕改好了');
      await jobAction(edit,'delete',undefined,0,409);
      await jobAction(next,'next');
      const remaining = await jobAction(remove,'delete');
      assert.deepEqual(remaining.jobs.map(job => job.id),[initial,next,edit]);
      await submit('要删除的指令',remove);
      await api('draft/leave',{});
      gated.get('创建短片').resolve();
      await api('draft/open',{id:draftId});
      const ready = async () => waitFor(async () => {
        const state = await api('state');
        if (state.jobs.some(job=>job.status==='failed')) throw Error(JSON.stringify(state.jobs));
        return state.trial?.url && state.jobs.some(job=>job.status==='ready') && state;
      });
      const apply = state=>api('trial',{draftId,id:state.trial.id,decision:'apply'});
      let trial = await ready();
      assert.equal(trial.project.shots.length,0);
      const reply = await fetch(base + trial.trial.url,{headers:{cookie,range:'bytes=0-255'}});
      assert.equal(reply.status,206);
      assert.ok(Buffer.from(await reply.arrayBuffer()).includes('ftyp'));
      await apply(trial);
      await waitFor(() => seen.includes('插队确认'));
      const question = await waitFor(async()=> (await api('state')).jobs.find(job=>job.status==='question'));
      await jobAction(question.id,'cancel',undefined,question.revision);
      trial = await ready();
      assert.equal(trial.project.shots[0].caption,'后台字幕验证');
      // A different field changed while the candidate was rendered.
      const current = await api('manual',{draftId,version:trial.version,name:'edit_shot',args:{shot_id:trial.project.shots[0].id,volume:75}});
      await apply(current);
      const finished = await api('state');
      assert.equal(finished.project.shots[0].caption,'字幕改好了');
      assert.equal(finished.project.shots[0].volume,75);
      assert.deepEqual(seen,['创建短片','插队确认','字幕改好了']);
      const clarificationId = newId();
      await submit('选哪个镜头',clarificationId);
      const clarify = await waitFor(async()=> (await api('state')).jobs.find(job=>job.status==='question'));
      assert.equal(clarify.question.options[0].label,'第一个');
      await api('chat/queue',{draftId,id:clarificationId,revision:clarify.revision,action:'answer',optionId:'1'});
      trial = await ready();
      assert.equal(trial.project.shots[0].volume,75);
      await api('trial',{draftId,id:trial.trial.id,decision:'discard'});
      assert.equal((await api('state')).project.shots[0].volume,75);
      await exec('ffmpeg',['-v','error','-f','lavfi','-i','color=c=blue:s=240x160:d=0.5',
        '-c:v','libx264','-pix_fmt','yuv420p',join(work,'reference.mp4')]);
      await api('reference/upload',await readFile(join(work,'reference.mp4')));
      draftId = (await api('upload?name=photo.jpg',photo)).draft.id;
      await submit('替换素材');
      trial = await ready();
      assert.equal(trial.project.shots[0].asset,null);
      const confirmed = await apply(trial);
      assert.ok(confirmed.project.shots[0].asset);
      assert.ok(confirmed.rendered);
    } finally {
      for (const gate of gated.values()) gate.resolve();
      const stopped = once(server,'exit');
      server.kill('SIGTERM');
      mock.closeAllConnections();
      mock.close();
      await stopped;
      await rm(work,{force:true,recursive:true});
    }
  });
