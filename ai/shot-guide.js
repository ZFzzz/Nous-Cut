// Each entry describes one editing gesture and its equivalent single-shot instruction.
const tools = [
  ['常用','时长','trim','拖动片段两端，或输入保留时长。','停留时间','调整后的时长','将第 N 段时长设为 2 秒。','all','sequence'],
  ['常用','替换','replace','点替换，从相册选一份新素材。','当前素材','同一位置换成新素材','把第 N 个镜头替换成我刚上传的照片。','all','visual'],
  ['常用','编辑','zoom','在画框内移动或缩放，检查实际取景。','原始取景','主体放大','把第 N 段放大到 120%。','all','sequence'],
  ['常用','分割','split','把播放头停在片段内部，点分割。','一个片段','切点前后两段','在第 N 段的中点切开，保留前后两段。','all','sequence'],
  ['常用','变速','speed','选择倍率，确认变速后的时长。','原速','慢速播放','把第 N 段改成 0.5 倍速。','video','sequence'],
  ['常用','音量','volume','拖动原声音量滑杆，可试听。','原声音量','原声调低','把第 N 段的原声音量调到 40%。','sound','sequence'],
  ['常用','复制','duplicate','在当前片段后插入独立副本。','一个片段','连续两个副本','在第 N 段后面插入它的一份独立副本。','all','sequence'],
  ['常用','删除','remove','从时间线移除所选片段，可撤销。','所选片段','后续镜头衔接','删除第 N 段，其余镜头保持原顺序。','all','sequence'],
  ['画面','动画','animation','选入场、出场或循环，调整作用时长。','直接出现','淡入画面','给第 N 段加 0.4 秒的入场淡入。','all','sequence'],
  ['画面','基础属性','keyframes','调整位置和缩放，按需在时间点加关键帧。','画面固定','逐渐推近','让第 N 段从 100% 慢慢放大，结尾达到 125%。','all','sequence'],
  ['画面','智能裁剪','ratio','在当前片段内选择跟随主体和取景区域。','固定取景','画框跟随主体','让第 N 段按人物位置智能取景，保留当前作品画幅。','all','native'],
  ['画面','调节','light','查看当前帧，调亮度、对比度等参数。','暗部较深','暗部提亮','把第 N 段的暗部提亮一点。','all','sequence'],
  ['画面','滤镜','warm','左右对照画面，再调滤镜强度。','原色','轻微暖调','给第 N 段加暖色滤镜。','all','sequence'],
  ['画面','画质提升','detail','预览所选镜头的增强结果。','纹理偏软','细节增强','为第 N 段应用 0.4 强度的基础锐化。','all','sequence'],
  ['画面','防抖','stabilize','对比稳定前后的画面和裁切范围。','手持晃动','画面稳定','给第 N 段0.4 强度的平移防抖。','video','sequence'],
  ['合成','蒙版','mask','选形状，再调位置、大小和羽化。','整幅可见','保留蒙版区域','给第 N 段加圆形蒙版，大小 80%。','all','sequence'],
  ['合成','切画中画','pip-top','将选中片段移入叠加轨，选择位置。','主轨素材','叠加小窗','把第 N 段移到画中画轨，放在右上角。'],
  ['合成','不透明度','opacity','拖动滑杆，在下层画面上看混合结果。','完全不透明','半透明','把第 N 段的不透明度设为 60%。','all','sequence'],
  ['合成','抠像','cutout','选主体或背景色，预览透明区域。','带背景','主体保留','抠出第 N 段的人物，让背景透明。','all','native'],
  ['合成','AI 消除','erase','在预览上涂抹要移除的区域，再试剪。','原来画面','选区已修补','消除第 N 段左上角的路牌，保留周围画面。'],
  ['声音','音频分离','tracks','提取所选视频原声到独立音轨。','音画绑定','独立音轨','把第 N 段的原声分离到独立音轨。','sound','sequence'],
  ['声音','音频降噪','isolate','试听原声，调节降噪强度。','环境底噪','声音更清晰','对第 N 段原声开启 0.5 强度的基础降噪。','sound','sequence'],
  ['声音','节拍','beats','在所选原声范围内添加节奏标记。','没有标记','重拍标记','只给第 N 段原声的重拍加标记。','sound','sequence'],
  ['时间','倒放','reverse','反转选中视频的播放方向。','正向播放','反向播放','倒放第 N 段，镜头原声静音。','video','sequence'],
  ['时间','定格','freeze','播放头停在要保留的一帧，再选停留时长。','连续画面','指定帧停住','将第 N 段原视频第 1 秒的画面定格 1 秒。','video','sequence']
];

export function selectedMaterialGuide(project, assets, shotId, {native = Boolean(globalThis.nousCutLocal)} = {}) {
  const index = project?.shots?.findIndex(shot => shot.id === shotId) ?? -1;
  const shot = project?.shots?.[index];
  const asset = assets?.find(item => item.id === shot?.asset);
  if (!shot || !asset) return null;
  const number = index + 1;
  const template = Boolean(project.template || project.reference);
  const type = asset.kind === 'video' ? '视频' : '照片';
  const label = '第 ' + number + (template ? ' 个素材槽' : ' 段' + type);
  const groups = {};
  const gestures = {};
  for (const [category,name,kind,gesture,before,after,example,scope,flag] of tools) {
    if (template && !['替换','编辑'].includes(name)) continue;
    if ((scope === 'video' || scope === 'sound') && asset.kind !== 'video') continue;
    if (scope === 'sound' && (asset.hasAudio === false || asset.audio === false)) continue;
    const prompt = example.replace('第 N 个镜头',label).replace('第 N 段',label);
    (groups[category] ??= []).push([name, prompt, kind, before, after, template && name === '编辑' ? undefined : flag==='native' ? (native ? 'sequence':undefined) : flag]);
    gestures[name] = gesture;
  }
  return {label, groups, gestures, number, type, template};
}
