import { randomUUID } from 'node:crypto';
import { applyTools, applyReplacements, checkShotScope, modelProject } from './project.mjs';
import { planEdit } from './model.mjs';
import { editMessage } from './edit-language.mjs';

export const working = job => ['running','preview'].includes(job.status);
export const outstanding = job => ['queued','running','preview','confirming','question','ready','failed'].includes(job.status);
export const same = (a,b) => JSON.stringify(a) === JSON.stringify(b);
const copy = value => structuredClone(value);

function questionOf(reply, project, assets, locale) {
  const calls = reply.tool_calls ?? [];
  if (!calls.length) {
    const title = (typeof reply.content === 'string' ? reply.content.trim() : '').slice(0,500);
    return {title:title || (locale ? editMessage(locale,'describeEdit') : '请补充你希望修改的位置或效果。'),options:[]};
  }
  if (calls.length !== 1 || calls[0].function.name !== 'ask_user') return null;
  const {question,options = []} = JSON.parse(calls[0].function.arguments);
  const clean = options.map((option,index) => {
    const shot = project.shots.find(shot => shot.id === option.shot_id);
    const asset = assets.get(option.asset_id);
    if (option.shot_id && !shot || option.asset_id && !asset) throw new Error('模型给出的选项已失效。');
    return {id:String(index+1),label:option.label,shotId:shot?.id,assetId:asset?.id,
      cover:asset?.cover ?? assets.get(shot?.asset)?.cover ?? shot?.cover};
  });
  return {title:question,options:clean};
}

export async function proposeEdit(config, project, assets, job, history, signal, executor) {
  if (executor && !project.template && !project.reference) return executor();
  checkShotScope(project,job.targetId);
  const context = modelProject(project);
  const items = [...assets.values()].map(({id,name,kind,duration,audio,width,height,label}) => ({id,name,kind,duration,audio,width,height,label}));
  const reply = await planEdit(config,context,items,job.text,history.slice(-12),job.targetId,signal,job.locale);
  const question = questionOf(reply,project,assets,job.locale);
  if (question) return {question};
  const calls = reply.tool_calls;
  checkShotScope(project,job.targetId,calls);
  const next = project.template || project.reference ? applyReplacements(project,assets,calls) : applyTools(project,assets,calls);
  return {project:next,operations:calls.map(call => call.function.name),
    answer: same(next,project)
      ? (job.locale && job.locale!=='zh-Hans' ? editMessage(job.locale,'noChange') : '当前作品已符合这项要求。')
      : editMessage(job.locale,'trialReady')};
}

export function makeTrial(base, project, operations, jobId, baseVersion) {
  return {id:randomUUID(),jobId,base:copy(base),project:copy(project),operations,baseVersion};
}

// Concurrent edits to different fields of existing shots can be combined.
// Timeline structure changes require a new trial if both sides changed the timeline.
export function mergeTrial(trial,current) {
  if (trial.project.concat || current.concat) {
    if (same(trial.base,current) || same(trial.project,current)) return copy(trial.project);
    throw new Error('当前作品已在试剪期间修改，请按当前版本重新试剪。');
  }
  function merge(base, proposed, now) {
    if (same(base,proposed)) return now;
    if (same(base,now) || same(proposed,now)) return proposed;
    if (base && proposed && now && !Array.isArray(base) && !Array.isArray(proposed) &&
        !Array.isArray(now) && [base,proposed,now].every(value => typeof value === 'object')) {
      const combined = {};
      for (const key of new Set([...Object.keys(base),...Object.keys(proposed),...Object.keys(now)])) {
        const value = merge(base[key],proposed[key],now[key]);
        if (value !== undefined) combined[key] = value;
      }
      return combined;
    }
    if ([base,proposed,now].every(Array.isArray) &&
        [base,proposed,now].every(list => list.every(item => item && typeof item.id === 'string')) &&
        same(base.map(item => item.id),proposed.map(item => item.id)) &&
        same(base.map(item => item.id),now.map(item => item.id))) {
      return base.map((item,index) => merge(item,proposed[index],now[index]));
    }
    throw new Error('当前作品的同一位置已修改，请按当前版本重新试剪。');
  }
  return merge(trial.base,trial.project,current);
}

export function validateVisualSelection(job, selection, project, assets) {
  assets=assets instanceof Map ? [...assets.values()] : assets;
  const expected=job.question?.visualTarget ?? job.visualSelection;
  if (!expected || !selection || typeof selection!=='object' || Array.isArray(selection) ||
      Object.keys(selection).some(key=>!['clipId','purpose','sourceAssetId','maskAssetId','strokes','quality'].includes(key)) ||
      selection.clipId!==expected.clipId || selection.purpose!==expected.purpose ||
      selection.quality!==undefined && selection.quality!==expected.quality ||
      expected.quality!==undefined && (selection.purpose!=='cutout' || !['standard','refined'].includes(expected.quality)) ||
      expected.sourceAssetId && selection.sourceAssetId!==expected.sourceAssetId ||
      !['cutout','erase','refine'].includes(selection.purpose)) throw new Error('视觉选区与当前问题不匹配，请重新选择。');
  const mappedId=project.concat?.links?.[selection.clipId]??selection.clipId;
  const shot=project.shots.find(item=>item.id===selection.clipId || item.id===mappedId);
  if (!shot || job.targetId && job.targetId!==selection.clipId || shot.asset!==selection.sourceAssetId) throw new Error('原素材已改变，请重新选择视觉目标。');
  const source=assets.find(item=>item.id===selection.sourceAssetId);
  const mask=assets.find(item=>item.id===selection.maskAssetId);
  if (!source || source.kind!=='image') throw new Error('精确选区目前支持图片，请选择图片素材。');
  const expectedRevision=job.question?.visualTarget ? job.revision : job.revision-1;
  if (!mask || mask.kind!=='image' || mask.visualMask!==true || mask.id===source.id || !/^[a-f0-9]{32}\.png$/i.test(mask.file??'') ||
      mask.visualMaskSourceAssetId!==source.id || mask.visualMaskClipId!==selection.clipId || mask.visualMaskJobId!==job.id || mask.visualMaskRevision!==expectedRevision) {
    throw new Error('选区图片无效或已移除，请重新选择。');
  }
  if (!job.question?.visualTarget && JSON.stringify(selection.strokes)!==JSON.stringify(expected.strokes)) throw new Error('视觉选区与当前问题不匹配，请重新选择。');
  if (selection.purpose==='refine' || selection.purpose==='cutout' && selection.strokes!==undefined) {
    const strokes=selection.strokes;
    if (!Array.isArray(strokes) || selection.purpose==='refine' && !strokes.length || strokes.length>64 || strokes.some(stroke=>
      !stroke || Object.keys(stroke).some(key=>!['tool','size','points'].includes(key)) ||
      !['brush','eraser'].includes(stroke.tool) || !Number.isFinite(stroke.size) || stroke.size<=0 || stroke.size>1 ||
      !Array.isArray(stroke.points) || !stroke.points.length || stroke.points.some(point=>!Array.isArray(point) || point.length!==2 ||
        point.some(value=>!Number.isFinite(value) || value<0 || value>1))) ||
      strokes.reduce((sum,stroke)=>sum+stroke.points.length,0)>8192) throw new Error('精修笔画无效，请重新绘制。');
    return {clipId:selection.clipId,purpose:selection.purpose,sourceAssetId:source.id,maskAssetId:mask.id,
      ...(expected.quality ? {quality:expected.quality} : {}),...(strokes.length ? {strokes:structuredClone(strokes)} : {})};
  }
  if (selection.strokes!==undefined) throw new Error('视觉选区与当前问题不匹配，请重新选择。');
  return {clipId:selection.clipId,purpose:selection.purpose,sourceAssetId:source.id,maskAssetId:mask.id,...(expected.quality ? {quality:expected.quality} : {})};
}

export function answerJob(job, data, project, assets = []) {
  if (job.status !== 'question' || job.revision !== data.revision) throw new Error('这条问题已更新，请重新选择。');
  if (job.question.visualTarget) {
    job.visualSelection=validateVisualSelection(job,data.visualSelection,project,assets);
    job.text = (job.text + '\n用户已在原图中选择目标。').slice(-6000);
    if (job.continuationText) job.continuationText = (job.continuationText + '\n用户已在原图中选择目标。').slice(-6000);
    job.question=null;
    job.status='queued';
    job.revision++;
    job.error=null;
    return;
  }
  const option = job.question.options.find(item => item.id === data.optionId);
  if (job.question.scopeTarget) {
    if (!option || !['project','clip'].includes(option.editScope) || job.question.scopeTarget.targetId!==job.targetId) {
      throw new Error('请选择本次调整的范围。');
    }
    job.editScope=option.editScope;
    if (option.editScope==='project') delete job.targetId;
  }
  const answer = option?.label ?? (typeof data.text === 'string' ? data.text.trim().slice(0,1800) : '');
  if (!answer) throw new Error('请选择或输入回答。');
  if (job.question.visualLocation) {
    job.userLocatedVisual=Boolean(option?.shotId || /左侧|右侧|中间|中央|上方|下方|左边|右边|前景|背景|第[一二三四五六七八九十\d]+(?:个|段|秒)|\d+(?:\.\d+)?\s*秒/.test(answer));
  }
  if (option?.shotId) {
    checkShotScope(project,option.shotId);
    if (job.targetId && job.targetId !== option.shotId) throw new Error('请先清除当前选区，再发起整片剪辑。');
    // Keep an entire-project instruction in its original scope.
  }
  job.text = (job.text + '\nAI：' + job.question.title + '\n用户回答：' + answer +
    (option?.shotId ? '（镜头 ID：' + option.shotId + '）' : '') +
    (option?.assetId ? '（素材 ID：' + option.assetId + '）' : '') +
    (option?.editScope==='clip' ? '（只裁当前素材，保持作品画幅不变）' : '')).slice(-6000);
  if (job.continuationText) job.continuationText = (job.continuationText + '\n用户回答：' + answer +
    (option?.editScope==='clip' ? '（只裁当前素材，保持作品画幅不变）' : '')).slice(-6000);
  job.question = null;
  job.status = 'queued';
  job.revision++;
  job.error = null;
}

export function trialSummary(trial) {
  if (!trial) return null;
  const ids = new Set(trial.base.shots.map(shot => shot.id));
  const modified = trial.project.shots.filter(shot => !ids.has(shot.id) ||
    !same(shot,trial.base.shots.find(base => base.id === shot.id)));
  const index = trial.project.shots.findIndex(shot => modified.some(item => item.id === shot.id));
  const start = trial.project.concat ? (trial.project.shots[index]?.start ?? 0)/1000 :
    trial.project.shots.slice(0,Math.max(index,0)).reduce((sum,shot) => sum + shot.duration,0)/1000;
  const duration = index >= 0 ? trial.project.shots[index].duration/1000 : 0;
  const labels={trimClip:'裁剪素材',splitClips:'分割素材',removeClips:'删除素材',moveClips:'调整顺序',
    updateClip:'调整片段',setClipTransform:'调整画面',frameClip:'调整构图',setClipSpeed:'调整速度',
    setClipSpeedCurve:'调整曲线速度',setTimelineVideo:'调整作品画幅',placeCaptions:'添加字幕',
    'captions.place':'添加字幕','media.cutout':'抠出主体','media.erase':'修复画面',detachAudio:'分离原声',
    concat_remove_speech_pauses:'剪掉口播长停顿',concat_align_shots_to_beats:'对齐配乐节拍',
    concat_duck_background_music:'说话时压低配乐',concat_follow_subject_vertical:'跟随主体转竖屏'};
  const fieldLabels={volume:'调整音量',brightness:'调整亮度',contrast:'调整对比度',saturation:'调整饱和度',
    zoom:'调整画面',offsetX:'调整画面',offsetY:'调整画面'};
  const fieldChanges=new Set();
  for (const shot of modified) {
    const before=trial.base.shots.find(item=>item.id===shot.id);
    if (!before) continue;
    for (const [field,label] of Object.entries(fieldLabels)) {
      if (!same(before[field],shot[field])) fieldChanges.add(label);
    }
  }
  const clips=project=>project.concat?.view?.timelines?.flatMap(timeline=>timeline.clips??[])??[];
  const priorClips=clips(trial.base);
  for (const clip of clips(trial.project)) {
    const prior=priorClips.find(item=>item.id===clip.id);
    if (!prior) continue;
    const light=effects=>effects?.filter(effect=>effect.id==='concat.exposure' || effect.id==='concat.adjust' && effect.params?.brightness!==undefined)
      .map(effect=>({id:effect.id,enabled:effect.enabled,brightness:effect.params?.brightness,stops:effect.params?.stops}));
    if (!same(light(prior.videoEffects),light(clip.videoEffects))) fieldChanges.add('调整亮度');
  }
  const changes=[...new Set((trial.operations??[]).flatMap(operation=>
    operation==='updateClip' && fieldChanges.size ? [...fieldChanges] : [labels[operation]??'调整作品']))].slice(0,6);
  return {id:trial.id,jobId:trial.jobId,operations:trial.operations,baseVersion:trial.baseVersion,
    url:trial.rendered?.url,originalUrl:trial.original?.url,start,duration,totalDuration:trial.project.sourceDuration ?? trial.project.shots.reduce((sum,shot)=>sum+shot.duration,0)/1000,
    changed:modified.map(shot=>shot.id),changes,qualityStatus:trial.rendered?.qualityStatus??'unchecked',
    qualityWarnings:trial.rendered?.qualityWarnings??[],error:trial.error,
    needsRender:Boolean(trial.needsRender),rendering:Boolean(trial.rendering)};
}

export const taskLabels = {queued:'等待剪辑',running:'正在理解指令',preview:'正在合成试剪',
  question:'等待你选择',ready:'试剪完成 · 待预览',confirming:'等待确认',failed:'剪辑失败'};

export function updateJob(draft, job, data) {
  const action = data.action;
  if (!job || job.revision !== data.revision) throw new Error('指令状态已改变，请刷新后重试。');
  if (action === 'answer') {
    if (job.question?.playheadTarget) {
      const duration=draft.project.sourceDuration ?? draft.project.shots.reduce((sum,shot)=>sum+shot.duration,0)/1000;
      if (data.optionId!=='current' || data.contextVersion!==draft.version || !Number.isFinite(data.playhead) ||
          data.playhead<0 || data.playhead>duration) throw new Error('播放位置已失效，请重新定位后再试。');
      job.playhead=data.playhead;
      job.contextVersion=data.contextVersion;
    }
    if (job.question?.visualTarget && job.revisionBase && draft.version!==job.revisionBase.version) {
      throw new Error('作品已更新，请重新发起视觉选择。');
    }
    answerJob(job,data,job.revisionBase?.project ?? draft.project,draft.assets);
    return;
  }
  if (action === 'cancel' && outstanding(job)) {
    job.status = 'canceled';
    job.steps=job.steps?.map(step=>step.status==='running'?{...step,status:'paused'}:step);
    job.revision++;
    if (draft.trial?.jobId === job.id) draft.trial = null;
    if (draft.replacement?.jobId === job.id) draft.replacement = null;
    return;
  }
  if (action === 'retry' && job.status === 'failed') {
    job.status = 'queued';
    job.steps=[];
    job.revision++;
    job.error = null;
    return;
  }
  if (job.status !== 'queued') throw new Error('这条指令已经开始处理。');
  if (action === 'edit') {
    const text = typeof data.text === 'string' ? data.text.trim() : '';
    if (!text || text.length > 1800) throw new Error('请输入 1 至 1800 字。');
    job.text = text;
    job.revision++;
  } else if (action === 'delete') {
    job.status = 'deleted';
  } else if (action === 'next') {
    const index = draft.jobs.indexOf(job);
    const first = draft.jobs.findIndex(item => item.status === 'queued');
    draft.jobs.splice(index,1);
    draft.jobs.splice(first,0,job);
  } else throw new Error('未知的排队操作。');
}

export function trialDecision(draft, data, commit) {
  const trial = draft.trial;
  const job = draft.jobs.find(job => job.id === trial?.jobId);
  if (!trial || trial.id !== data.id || job?.status !== 'ready') throw new Error('这次试剪已更新。');
  if (data.decision === 'apply') {
    if (!trial.rendered && (trial.project.shots.length || trial.project.sourceDuration > 0)) throw new Error('请先生成试剪预览。');
    const project = mergeTrial(trial,draft.project);
    if (!project.concat && !project.template && !project.reference) applyTools(project,draft.assets instanceof Map ? draft.assets : new Map(draft.assets.map(asset=>[asset.id,asset])),[]);
    commit(draft,project);
    if (same(project,trial.project) && trial.rendered) draft.rendered = {...trial.rendered,version:draft.version};
    job.status = 'done';
  } else if (data.decision === 'discard') {
    job.status = 'canceled';
  } else if (data.decision === 'revise' || data.decision === 'rebase') {
    const text = typeof data.text === 'string' ? data.text.trim() : '';
    if (data.decision === 'revise' && (!text || text.length > 1800)) throw new Error('请描述你想怎样继续修改。');
    if (data.decision === 'revise') {
      job.text = (job.text + '\n用户审看试剪后补充：' + text).slice(-6000);
      job.revisionBase = {base:trial.base,project:trial.project,version:trial.baseVersion};
      job.continuationText = text;
      job.completedOperations = [];
      job.completedCommands = [];
      job.visualSelection = null;
    } else {
      job.revisionBase = null;
      job.continuationText = null;
      job.visualSelection = null;
    }
    job.status = 'queued';
    job.revision++;
    job.error = null;
  } else throw new Error('请选择试剪操作。');
  draft.trial = null;
}

export function nextJob(draft) {
  if (!draft || draft.deletedAt || draft.replacement || draft.trial ||
    draft.jobs.some(job => ['question','ready','confirming'].includes(job.status))) return null;
  return draft.jobs.find(working) ?? draft.jobs.find(job => job.status === 'queued');
}

export function jobList(jobs) {
  return jobs.filter(outstanding).map(({revisionBase,...job})=>job);
}
