import { selectedMaterialGuide } from './shot-guide.js';
import { concatHelpEntries } from './concat-help.mjs';

const groups = {
  '从想法开始': [
    ['照片做成短片','用刚选的照片按顺序做成 9:16 竖屏，每张停留 2 秒。','sequence','刚选的照片','按顺序播放','sequence'],
    ['画面太远','把第 1 段放大到 120%，其他镜头和原声保持原样。','zoom','主体偏小','只放大目标镜头','sequence'],
    ['镜头停久一点','把第 1 段的时长改为 3 秒，保持其他镜头的顺序。','trim','停留较短','目标镜头停留 3 秒','sequence'],
    ['音乐盖过人声','把背景音乐音量调到 15%，保留镜头原声的音量。','music','配乐盖过说话声','只降低配乐','existingMusic'],
    ['给镜头加一句话','在第 1 段加上“出发了”，其他段的文字保持原样。','caption','没有这行字','这一段显示指定文字','sequence'],
    ['只保留中间两秒','把第 1 段从原视频第 3 秒剪起，保留 2 秒，原声音量不变。','trim','从头播放','只播放第 3 至 5 秒','videoTrim'],
    ['放大后停住','让第 1 段从 100% 缓缓推近，到镜头结尾放大到 125%。保留原声。','keyframes','固定构图','开头到结尾逐渐推近','sequence'],
    ['加个小窗说明细节','把刚上传的细节照片放在第 1 段右下角，宽度占三分之一，到镜头结束时消失。','pip','单画面','主画面和细节同时可见','sequence'],
    ['换照片也保留模板','用刚上传的照片替换第 1 个素材槽，保留原模板的文字、画框和音轨。','replace','原槽位内容','只替换选中的素材','template'],
    ['只换一张照片','把第 1 个镜头换成刚上传的照片，保留其余素材和顺序。','replace','当前照片','目标换成新照片','visual']
  ],
  '剪镜头': [
    ['用素材组片','用刚上传的照片做一条 9:16 视频，每张停留 2 秒。','sequence','分散的素材','按顺序组成 6 秒视频','sequence'],
    ['分割','在第 2 段 1.5 秒的位置切开，保留前后两段。','split','一整段','切开后成为两段','sequence'],
    ['取中间一段','第 2 段从原视频第 3 秒开始，只保留 2 秒。','trim','从 0 秒开始','保留原素材 3–5 秒','sequence'],
    ['删除镜头','删掉第 3 段，其余镜头按原顺序接起来。','remove','① → ② → ③ → ④','① → ② → ④','sequence'],
    ['调整顺序','把第 3 段挪到最前面，剩下的顺序不变。','reorder','① → ② → ③','③ → ① → ②','sequence'],
    ['替换照片或视频','把第 1 个镜头换成我刚上传的照片，其他地方保持原样。','replace','原素材','换成新素材','visual'],
    ['变速','第 2 段改成 0.5 倍速，前后镜头速度不变。','speed','1× 正常速度','0.5× 慢速','sequence'],
    ['复制','把第 2 段复制一次，紧接在原镜头后面。','duplicate','②','② → ②','sequence'],
    ['倒放','把第 2 段视频倒着播，这段原声静音，其余镜头不动。','reverse','起点 → 终点','终点 → 起点','sequence'],
    ['定格','将第 2 段原视频第 1 秒的画面定格 1 秒。','freeze','连续画面','指定帧停留 1 秒','sequence'],
    ['关闭联动','拖动第 2 段时，让它的字幕和配乐留在原处。','tracks','视频与字幕共同移动','仅视频轨道移动'],
    ['切换为画中画','把第 2 段改成叠在主画面上的小窗，位置放在右上角。','pip-top','第 2 段是全屏','第 2 段叠在主画面上'],
    ['智能剪口播','剪掉口播里的长停顿、口头禅和说错的句子，保留完整表达。','split','说话 → 停顿 → 说话','说话 → 说话']
  ],
  '画面': [
    ['放大','把第 1 段画面从中心放大到 120%，整段保持这个大小。','zoom','原大小','放大到 120%','sequence'],
    ['关键帧','让第 1 段从正常大小开始，到第 2 秒慢慢放大到 140%，之后停住。','keyframes','整段保持 100%','0 秒 100% → 2 秒 140%','sequence'],
    ['画中画','把我上传的花絮放在第 1 段右下角，从 0 秒到 2 秒，小窗占画面约三分之一。','pip','一个全屏画面','右下角出现小窗','sequence'],
    ['基础属性','把第 2 段向右平移一点，再顺时针转 10 度。','rotate','原位置','向右并旋转 10°'],
    ['入场、出场和循环动画','第 1 张照片用 0.5 秒淡入，最后 0.5 秒淡出，中间轻轻来回浮动。','animation','直接出现','淡入 → 浮动 → 淡出'],
    ['不透明度','把右下角的画中画调到 60% 不透明度，主画面不变。','opacity','小窗完全遮挡底图','还能看到小窗后的画面'],
    ['素材不透明度','把第 2 段素材的不透明度调到 60%。','opacity','素材完全不透明','素材半透明','sequence'],
    ['比例','把新片做成 9:16 竖屏，适合手机全屏看。','ratio','16:9 横屏','9:16 竖屏','sequence'],
    ['智能裁剪','让第 2 段按人物位置智能取景，保留当前作品画幅。','ratio','固定取景','画框跟随人物','native'],
    ['背景','把竖屏视频放到 16:9，左右用原画面的虚化填满。','background','两边空白','用模糊画面填满'],
    ['人物抠像','抠出第 2 段的人物，让人物周围的背景透明。','cutout','人物与原背景','保留人物与发丝边缘','native'],
    ['主体抠像','抠出第 2 段的商品，让背景透明；有多个主体时先让我选择。','cutout','商品与原背景','保留选中的商品','native'],
    ['色度抠像','去掉第 2 段的绿色幕布，柔化边缘并减轻绿边。','cutout','主体前景与绿幕','去掉绿幕，保留前景','native'],
    ['蒙版','让第 2 段只显示圆形区域，蒙版大小为 80%。','mask','完整画面','圆形区域','sequence'],
    ['镜头追踪','让“主角”这个标签跟着人物移动，保持在头顶。','track','文字固定在画面','文字随人物移动'],
    ['运动模糊','只在第 2 段快速推近时加一点拖影，让移动更自然。','blur','推近时画面很硬','移动方向有轻微拖影'],
    ['防抖','给第 2 段视频加 0.4 强度的平移防抖。','stabilize','画面左右晃动','减轻平移抖动','sequence']
  ],
  '颜色和特效': [
    ['调节','把第 2 段的整体亮度提高到 0.1，对比度设为 1.1。','light','原亮度','整体提亮并增强对比','sequence'],
    ['滤镜','给第 2 段加胶片滤镜，原声保持原样。','warm','原色','胶片色调','sequence'],
    ['特效','在第 1 段最后 0.3 秒做一个轻微闪白，其他地方不加。','flash','直接切镜头','切镜前短暂闪白'],
    ['智能打光','人物左脸太暗，把左侧补亮一点，背景亮度保持原样。','light','脸一侧较暗','暗侧补光'],
    ['美颜美体','稍微平滑皮肤，保留纹理和脸型，身形不要变化。','soft','皮肤纹理明显','轻度平滑'],
    ['眼神修正','把看提词器的视线轻微移向镜头，保留眨眼。','track','眼睛看画面侧边','视线转向镜头'],
    ['画质提升和 AI 超清','把这段有压缩噪点的视频清晰一些，保留原来的颜色和构图。','detail','细节发糊','边缘纹理更清楚'],
    ['基础锐化','为第 2 段应用 0.4 强度的基础锐化。','detail','边缘偏软','边缘更清晰','sequence'],
    ['AI 扩展','把画面左右扩到 16:9，让新增部分延续原背景。','background','只有现有画面','两侧自然延伸'],
    ['AI 消除','移除画面左上角的路牌，补上后面的天空。','erase','左上角有路牌','路牌区域补成背景'],
    ['局部重绘','把右下角那把红伞换成蓝色，周围画面不变。','repaint','红色局部','局部变蓝']
  ],
  '声音': [
    ['调音量和静音','把第 2 段原声调到 40%，其他镜头原声不变。','volume','原声 100%','原声 40%','sequence'],
    ['添加配乐','用我上传的音频做背景音乐，音量 25%。','music','只有镜头原声','加入 25% 的背景乐','sequence'],
    ['换音乐或关闭配乐','关掉现在的背景音乐，保留视频里说话的声音。','mute','原声 + 背景乐','只保留原声','sequence'],
    ['音频分离和提取音乐','把第 2 段视频的原声提取成独立音轨。','tracks','画面和声音在一起','声音独立成轨','sequence'],
    ['人声分离','只留下说话的人声，压掉背景音乐；人声保持原音量。','isolate','人声与背景乐混合','只剩人声'],
    ['音频降噪','对第 2 段视频的原声开启 0.5 强度的基础降噪。','isolate','原声含底噪','减轻持续底噪','sequence'],
    ['人声美化','让旁白更清晰一点，压低齿音，保留原本的音色。','volume','有突出的高音峰','声音更平稳'],
    ['换音色','把旁白换成更温柔的中性声音，语速和停顿保持一致。','voice','原音色','温柔的中性音色'],
    ['AI 配音','用自然的普通话女声朗读开场文案，语速稍慢。','voice','文字稿','按文案生成朗读'],
    ['克隆音色','用我授权的录音作为音色参考，读英文：Welcome to our wedding.','voice','参考录音 + 英文文案','按参考音色读英文'],
    ['录音','从开头录一条旁白，保留现有相册素材。','voice','没有旁白','新增录音轨'],
    ['音效和 AI 音效','在第一次切镜头的位置加一声轻柔的翻页音，不要盖过说话。','effect','切镜时无提示音','切点出现短音效'],
    ['AI 音乐','给开场生成一段轻快钢琴配乐，节奏舒缓，没有人声。','music','没有配乐','新增轻柔的钢琴段'],
    ['节拍','让相册的前三个切换点对齐背景乐的前三个重拍。','beats','切点和重拍错开','切点落在重拍上'],
    ['原声节拍标记','只给第 2 段视频的原声添加重拍标记。','beats','没有标记','原声重拍标记','sequence'],
    ['抖音收藏音乐','用我选中的收藏音乐作为配乐，截取副歌前 10 秒。','music','工程没有这首配乐','配乐使用指定区间']
  ],
  '文字和字幕': [
    ['新建字幕或文本','在第 1 段底部加一句“欢迎来参加我们的婚礼”。','caption','画面没有字幕','底部出现指定文字','sequence'],
    ['替换模板文字','把模板里“新郎”这层改成“张丰”，保留字体和动画。','text','新郎：原名字','新郎：张丰','title'],
    ['自动识别字幕','把所有普通话对白识别成简体中文字幕，按说话时间出现。','caption','只听到对白','对白变成同步字幕'],
    ['识别歌词','识别副歌歌词，每句按唱到的时间出现。','lyrics','只听到歌声','歌词逐句亮起'],
    ['文字模板','给开场加一个细衬线大标题，白色，适合婚礼。','title','画面没有标题','出现婚礼开场标题'],
    ['智能包装','给这段口播加开场标题、字幕和结尾提示，整体用简洁白字。','title','原口播','搭配标题与字幕'],
    ['AI 文案','给开场写一句 15 字以内的欢迎语，适合放在屏幕中间。','text','空白','欢迎来参加我们的婚礼'],
    ['贴纸','在第 2 段人物旁边加一个小爱心，放在不挡脸的位置。','sticker','没有贴纸','人物旁出现爱心'],
    ['涂鸦笔','用一条手绘白线把右边的礼物轻轻圈出来。','draw','没有标记','礼物被线圈标出来']
  ],
  '参考和生成': [
    ['参考视频拆镜','【在这里粘贴参考视频链接】','split','一条参考视频','按场景切成可填素材的镜头','reference'],
    ['套模板换素材','把模板第 1 个素材槽换成我上传的第一张照片，音乐和动画沿用原样。','replace','模板原照片','新照片沿用同样排版','template'],
    ['AI 生图','生成一张竖屏婚礼邀请卡，奶油白底、留出上方文字位置。','generate','只有文字描述','得到一张邀请卡图片'],
    ['AI 生成视频','生成 4 秒的花瓣慢慢落下画面，竖屏，适合作为开场。','animation','只有文字描述','一段花瓣落下的动态视频'],
    ['AI 对口型','让画面中的人物对上我上传的配音，只调整嘴部。','voice','嘴型和语音错开','嘴型跟随配音'],
    ['智能 HDR','导出时开启智能 HDR，让亮部有更宽的表现范围。','light','普通动态范围','导出 HDR 视频','export']
  ]
};

export function nativeHelp(project, assets, shotId, tools) {
  const material = selectedMaterialGuide(project, assets, shotId,{native:true});
  const template = Boolean(project?.template || project?.reference);
  if (tools && !template) return {label:material?.label,entries:concatHelpEntries(tools,material)};
  return {label:material?.label,entries:Object.entries(material?.groups ?? groups).flatMap(([group,items]) =>
    items.map(([title,prompt,kind,before,after,flag]) => {
      let reason = !flag ? '效果教学 · 当前对话编辑尚未接入此操作。' : '';
      if (globalThis.nousCutCapabilities?.concat && !template) {
        const supported=new Set(['关闭联动','切换为画中画','基础属性','入场、出场和循环动画','不透明度','背景','特效','画质提升和 AI 超清',
          '画质提升','AI 消除','人声分离','人声美化','AI 配音','克隆音色','节拍','自动识别字幕','新建字幕或文本','文字模板','智能包装','贴纸',
          '变速','倒放','定格','基础锐化','滤镜','蒙版','动画','防抖','不透明度','音频降噪','智能 HDR']);
        if (supported.has(title)) reason='';
      }
      if (flag === 'export' && !globalThis.nousCutCapabilities?.concat) reason = '当前原生版支持 SDR 导出。';
      if (title === '主体抠像' && globalThis.nousCutCapabilities?.subjectCutout === false)
        reason = '智能主体抠像需要 iOS 17 或更新版本，可使用人物或自定义画笔抠像。';
      if (template && !['visual','template','title','reference'].includes(flag))
        reason = '当前作品沿用参考片版式，可替换素材和已有文字。';
      if (title==='智能裁剪' && globalThis.nousCutCapabilities?.concat && !template) {
        return {group,title:'填充画幅',prompt:material?`让${material.label}填满当前画幅，居中裁掉超出边缘的部分。`:'让第 2 段填满当前画幅，居中裁掉超出边缘的部分。',
          kind,before:'画面留有空边',after:'居中填满画幅',available:!reason,reason};
      }
      return {group,title,prompt,kind,before,after,available:!reason,reason,gesture:material?.gestures[title]};
    }))};
}

const originalTrack = {
  sequence:['1','2','3'],split:['A'],trim:['0 秒','8 秒'],remove:['1','2','3','4'],
  reorder:['1','2','3'],speed:['0','1','2'],duplicate:['2'],reverse:['首','中','末'],
  freeze:['播放'],tracks:['画面 + 音频'],beats:['·','●','·','●'],keyframes:['0 秒 · 100%','2 秒 · 100%']
};
const timeline = {
  sequence:['1','2','3'],split:['A','B'],trim:['3 秒','5 秒'],remove:['1','2','4'],
  reorder:['3','1','2'],speed:['0','1','2','3','4'],duplicate:['2','2'],reverse:['末','中','首'],
  freeze:['播放','定格'],tracks:['画面','音频'],beats:['●','●','●'],keyframes:['0 秒 · 100%','2 秒 · 140%']
};
const labels = {
  caption:'欢迎来参加我们的婚礼',text:'新郎：张丰',lyrics:'这一天，终于来了',title:'婚礼开场',
  sticker:'♡',erase:'路牌',repaint:'●',track:'主角',generate:'婚 礼 邀 请'
};

function element(tag, text, className) {
  const node = document.createElement(tag);
  if (text) node.textContent = text;
  if (className) node.className = className;
  return node;
}

const audioExamples = ['volume','music','mute','isolate','voice','effect'];
function figure(kind, after, caption) {
  const frame = element('div','', 'example-frame sample-' + kind + (after ? ' effect-' + kind : ''));
  frame.setAttribute('aria-hidden','true');
  const artwork = element('span','','example-image');
  artwork.setAttribute('aria-hidden','true');
  frame.append(artwork);
  if (['mask','opacity'].includes(kind) || after && ['pip','pip-top'].includes(kind)) {
    const inset = element('span','','example-inset');
    inset.setAttribute('aria-hidden','true');
    frame.append(inset);
  }
  if (!after && kind === 'erase') frame.append(element('span',labels.erase,'example-label'));
  if (!after && kind === 'text') frame.append(element('span','新郎：原名字','example-label'));
  if (!after && kind === 'repaint') frame.append(element('span',labels.repaint,'example-label recolor-original'));
  if (!after && kind === 'track') frame.append(element('span',labels.track,'example-label'));
  if (after && labels[kind] && kind !== 'erase') frame.append(element('span',labels[kind],'example-label'));
  if (after && kind === 'draw') frame.append(element('span','','example-circle'));
  if (audioExamples.includes(kind)) {
    const sound = element('span','','example-sound');
    for (let i=0; i<17; i++) sound.append(element('i'));
    frame.append(sound);
  }
  const parts = after ? timeline[kind] : originalTrack[kind];
  if (parts) {
    const track = element('span','','example-track');
    track.append(...parts.map(part => element('span',part)));
    frame.append(track);
  }
  const figure = element('figure');
  const description = element('figcaption');
  description.append(element('strong',after ? '处理后' : '处理前'),element('span',caption));
  figure.append(frame,description);
  return figure;
}

const animate = new Set(['speed','reverse','keyframes','animation','track','blur','stabilize','flash']);
export function setupHelp({state, selectedShotId = () => null, usePrompt, openExport}) {
  const dialog = document.getElementById('help-dialog');
  const search = document.getElementById('help-search');
  const tabs = document.getElementById('help-tabs');
  const index = document.getElementById('help-index');
  const detail = document.getElementById('help-example');
  const context = document.getElementById('help-context');
  const onlyAvailable = document.getElementById('help-available');
  onlyAvailable.addEventListener('change', draw);
  let group, selected;
  let catalog = groups;
  let material;

  function targetNumber() {
    const shots = state()?.project?.shots ?? [];
    const index = shots.findIndex(shot => shot.id === selectedShotId());
    return index >= 0 ? index + 1 : null;
  }

  function promptFor(item) {
    const [name, prompt] = item;
    if (material) return prompt;
    const number = targetNumber();
    if (!item[5] || name === '调整顺序') return prompt;
    const count = state()?.project?.shots?.length ?? 0;
    const exampleNumber = Number(prompt.match(/第 (\d+) /)?.[1]);
    const target = number ?? (count && exampleNumber > count ? 1 : null);
    if (!target) return prompt;
    return prompt.replace(/第 [123] (段|个镜头|个素材槽)/, '第 ' + target + ' $1');
  }

  function unavailable(item) {
    const [name,,kind,,,flag] = item;
    const current = state();
    const project = current?.project;
    const shots = project?.shots ?? [];
    const assets = current?.assets ?? [];
    const visual = assets.filter(asset => ['image','video'].includes(asset.kind));
    const template = project?.template || project?.reference;
    const prompt = promptFor(item);
    const target = shots[(Number(prompt.match(/第 (\d+) /)?.[1]) || 1) - 1];
    if (material?.template && name === '编辑') return '可在当前素材的「裁剪」里调整取景。';
    if (!flag) return '效果教学 · 当前对话编辑尚未接入此操作。';
    if (flag === 'native' && !window.nousCutLocal) return '此操作需要使用 iOS 原生版。';
    if (flag === 'reference') return '';
    if (flag === 'export') {
      if (window.nousCutLocal || window.webkit?.messageHandlers?.nousCut) return '此设备上的独立版支持 SDR 导出。';
      return shots.length && shots.every(shot => shot.asset) ? '' : '先填好镜头，再打开导出设置。';
    }
    if (flag === 'title') return project?.titles?.length ? '' : '先打开含可替换文字层的模板或参考片。';
    if (flag === 'template') return template && visual.length ? '' : '先打开模板，再添加用于替换的照片或视频。';
    if (template && flag !== 'visual') return '当前作品沿用模板版式。可先试「只换一张照片」或「替换模板文字」。';
    if (flag === 'visual') return shots.length && visual.length ? '' : '先选素材并建立镜头，再指定要替换的片段。';
    if (name === '照片做成短片' || name === '用素材组片' || kind === 'ratio')
      return visual.length ? '' : '先点首页＋选照片或视频，再用这句组片。';
    if (flag === 'existingMusic' && !project?.music) return '先为作品添加一条配乐。';
    if (!shots.length) return '先把素材加入作品，再选择要调整的镜头。';
    if (kind === 'reorder' && shots.length < 3) return '这句示例用到第 3 段，请先准备至少三个镜头。';
    if (kind === 'mute' && !project.music) return '先为作品添加一条配乐。';
    if (name === '添加配乐' && !assets.some(asset => asset.kind === 'audio')) return '先添加作为配乐的音频文件。';
    if (name === '取中间一段' || flag === 'videoTrim') {
      const source = assets.find(asset => asset.id === target?.asset);
      if (source?.kind !== 'video') return '先选中一个视频镜头，再截取其中的时间段。';
      if (Number(source.duration) < 5) return '这句需要至少 5 秒的原视频。';
    }
    if (kind === 'keyframes' && name === '关键帧' && target?.duration < 2000)
      return '这句在第 2 秒放大，请选至少 2 秒的镜头。';
    if (kind === 'pip' && name === '画中画' && target?.duration < 2000)
      return '这句要显示 2 秒的小窗，请选至少 2 秒的镜头。';
    if (kind === 'volume' && !assets.some(asset => asset.id === target?.asset && asset.kind === 'video')) return '先选中带原声的视频镜头。';
    if (kind === 'pip' && !visual.length) return '先添加一份用作小窗的照片或视频。';
    return '';
  }

  function drawExample() {
    if (!selected) {
      detail.replaceChildren(element('p',onlyAvailable.checked ? '当前没有可用示例。关闭筛选可查看准备步骤与效果教学。' : '没有匹配的示例。试试搜「放大」或「字幕」。','empty-state'));
      return;
    }
    const [name,,kind,before,after,flag] = selected;
    const prompt = promptFor(selected);
    const reason = unavailable(selected);
    const compares = element('div','','example-compare');
    compares.append(figure(kind,false,before),figure(kind,true,after));
    const actions = element('div','','actions help-actions');
    if (animate.has(kind)) {
      const play = element('button','播放效果','subtle play-example');
      play.type = 'button';
      play.addEventListener('click',() => {
        const frame = compares.querySelector('.effect-' + kind);
        frame.classList.remove('playing');
        requestAnimationFrame(() => requestAnimationFrame(() => frame.classList.add('playing')));
      });
      actions.append(play);
    }
    if (!reason) {
      const use = element('button',flag === 'export' ? '打开导出设置' : '试试这句','accent');
      use.type = 'button';
      use.addEventListener('click',() => {
        if (flag !== 'export' && !usePrompt(prompt)) return;
        dialog.close();
        if (flag === 'export') openExport();
      });
      actions.append(use);
    } else {
      actions.append(element('p',reason,'hint'));
    }
    const quote = element('div','','example-prompt');
    quote.append(element('h4','可以这样说'),element('p',prompt));
    if (material) quote.append(element('small', '手动操作 · ' + material.gestures[name], 'hint'));
    if (['画面太远','放大后停住','只换一张照片','音乐盖过人声','只保留中间两秒'].includes(name)) {
      const tips = {
        '画面太远':'“放大到 120%”给出最终大小。“原声保持原样”限定修改范围。',
        '放大后停住':'说出开始和结束时的大小，AI 才知道你想让画面慢慢动起来。',
        '只换一张照片':'同时指出要换掉的镜头，以及要填进去的那份素材。',
        '音乐盖过人声':'点名“背景音乐”。原声和配乐可以分别调。',
        '只保留中间两秒':'“从第 3 秒开始”指原视频时间。“保留 2 秒”是剪完后的长度。'
      };
      quote.append(element('small',tips[name],'hint'));
    }
    detail.replaceChildren(element('h3',name),compares,quote,actions);
  }

  function draw() {
    const query = search.value.trim().toLowerCase();
    const matches = query ? Object.values(catalog).flat().filter(item => [item[0], promptFor(item), item[3], item[4]].join(' ').toLowerCase().includes(query)) : catalog[group];
    const shown = onlyAvailable.checked ? matches.filter(item => !unavailable(item)) : matches;
    if (!shown.includes(selected)) selected = shown[0];
    tabs.replaceChildren(...Object.keys(catalog).map(name => {
      const tab = element('button',name,'category-button');
      tab.type = 'button';
      tab.setAttribute('aria-pressed',String(!query && name === group));
      tab.addEventListener('click',() => {
        search.value = '';
        group = name;
        selected = null;
        draw();
        [...tabs.children].find(button => button.textContent === name)?.focus();
      });
      return tab;
    }));
    index.replaceChildren(...shown.map(item => {
      const button = element('button',item[0],'example-item');
      button.type = 'button';
      button.setAttribute('aria-pressed',String(item === selected));
      button.addEventListener('click',() => {
        selected = item;
        for (const row of index.children) row.setAttribute('aria-pressed',String(row === button));
        drawExample();
        if (matchMedia('(max-width: 620px)').matches) detail.scrollIntoView({block:'nearest'});
      });
      return button;
    }));
    index.scrollTop = 0;
    drawExample();
  }
  search.addEventListener('input',draw);
  function openHelp(example) {
    const project = state()?.project;
    onlyAvailable.checked = false;
    search.value = '';
    group = project?.titles?.length ? '文字和字幕' : project?.reference ? '剪镜头' : '从想法开始';
    selected = project?.titles?.length ? groups[group][1] : project?.reference ? groups[group][5] : null;
    material = selectedMaterialGuide(project, state()?.assets, selectedShotId());
    catalog = material?.groups ?? groups;
    if (material) {
      group = Object.keys(catalog)[0];
      selected = catalog[group].find(item => item[0] === (material.template ? '替换' : material.type === '视频' ? '时长' : '编辑'));
    }
    if (example) {
      group = Object.keys(catalog).find(name => catalog[name].some(([title]) => title === example)) ?? group;
      selected = catalog[group].find(([title]) => title === example) ?? selected;
    }
    document.getElementById('help-title').textContent = material ? '这段素材怎么改' : '怎么和 AI 说';
    document.querySelector('label[for="help-search"]').textContent = material ? '搜索当前素材的操作' : '搜索功能或效果';
    search.placeholder = material ? '搜索这段素材的操作' : '搜索效果，如关键帧、画中画';
    context.textContent = material ? '当前范围 · ' + material.label : project?.template ? '当前是模板作品。可以换素材、改文字，沿用原有样式。' : '说清楚哪一段、怎么改、想要什么效果。';
    draw();
    dialog.showModal();
    dialog.querySelector('.close').focus();
    [...index.children].find(button => button.getAttribute('aria-pressed') === 'true')?.scrollIntoView({block:'nearest',inline:'nearest'});
  }
  document.getElementById('help').addEventListener('click',() => openHelp());
  for (const button of document.querySelectorAll('[data-help-example]')) {
    button.addEventListener('click',() => openHelp(button.dataset.helpExample));
  }
}
