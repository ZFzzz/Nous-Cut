// SPDX-License-Identifier: AGPL-3.0-or-later
import { workflowTools } from './concat-workflows.mjs';
import { highlightTools } from './concat-highlights.mjs';

// Examples describe the editing tools exposed by the native editor.
const groups = {
  '剪辑': [
    ['addClip|addClipsInSequence','照片做成短片','把刚导入的照片按顺序加入主轨，每张停留 2 秒。','照片尚未组片','按选择顺序播放'],
    ['addClipAtFirstFree','添加到空闲轨道','把新上传的视频从播放位置开始，放入一条空闲轨道。','新素材在素材库中','新轨道显示该素材'],
    ['trimClip','时长','看看{素材}有没有人物出现，告诉我采样画面里看到了什么。','尚未查看画面','描述采样画面'],
    ['splitClips','分割','在{素材}开始后的第 1.5 秒分割，保留前后两段。','一个完整片段','分为两个独立片段'],
    ['setClipSpeed','匀速变速','把{素材}改成 2 倍速，并保留原来的音调。','正常速度','片段以两倍速播放'],
    ['moveClips','调整顺序','把{素材}移到作品最前面，其余片段依次接在后面。','目标片段位于后面','目标片段移到最前面'],
    ['moveClipsToNewTrack','移到新轨道','把{素材}移到一条新的上层轨道，开始时间保持原样。','素材位于原轨道','素材进入独立轨道'],
    ['duplicateClips','复制','复制{素材}一次，紧接在原片段后面。','一个片段','原片段后增加一份副本'],
    ['removeClips','删除','删除{素材}，让同一轨道后面的片段接上。','存在目标片段','删除后接好后续片段'],
    ['replaceClipMedia|clips.replace','替换','用我刚上传的照片替换{素材}，保留该片段的时间位置和现有样式。','原来的素材内容','保留片段设置并换入新素材'],
    ['clips.reverse','倒放','让{素材}倒着播放，这段原声静音。','从开头播放到结尾','从结尾播放到开头'],
    ['clips.freeze|freezeFrame','定格','把{素材}原视频第 2 秒的画面定格为 1 秒的片段。','连续播放的视频','指定画面停留 1 秒'],
    ['mergeClips','合并片段','把主轨相邻的前两段合并，保留它们现在的顺序。','两个相邻片段','合并后的片段'],
    ['consolidateClips','整合片段','把主轨前两段整合为一个片段，沿用当前作品规格。','分开的编辑片段','合成为一个片段'],
    ['batch','组合编辑','把{素材}改成 2 倍速，原声音量 20%，不透明度 80%。','速度和声音保持原设置','一次应用指定的三项修改']
  ],
  '画面': [
    ['setClipTransform','基础属性','把{素材}放大到 120%，顺时针旋转 10 度，保持水平居中。','原来的大小和角度','放大并旋转'],
    ['frameClip','填充画幅','只调整{素材}的取景，让人物居中、头顶留一点空间，保持作品画幅。','原来的取景','调整当前素材取景'],
    ['updateClip','裁剪','将{素材}左右各裁掉 10%，上下边缘保持原样。','完整画面','去掉左右边缘'],
    ['updateClip','翻转','将{素材}水平镜像翻转。','原来的方向','左右镜像'],
    ['updateClip','不透明度','把{素材}的不透明度调到 45%，保留原来的音量。','完全不透明','降低素材不透明度'],
    ['updateClip','调节','{素材}画面有点暗，帮我提亮一点。','原来的亮度','画面适度提亮'],
    ['updateClip|catalogue.list','滤镜','给{素材}添加胶片滤镜，保留原声音量。','原色画面','使用胶片色调'],
    ['updateClip','蒙版','给{素材}添加居中的圆形蒙版，直径占画面宽度的 80%。','完整矩形画面','只显示圆形区域'],
    ['updateClip','混合模式','把{素材}的混合模式改为滤色，保留不透明度。','默认叠放方式','使用滤色混合'],
    ['addLayerClip','添加特效层','在作品开头的 0 到 2 秒添加一个轻微模糊的特效层。','原来的画面','指定区间出现特效层'],
    ['addTransitionClip','转场','在主轨第 1 段和第 2 段之间添加 0.4 秒的叠化转场。','直接切换镜头','叠化切换'],
    ['addShapeClip|shapes.list','图形','在作品开头 2 秒添加一个白色圆形，放在画面右上角。','没有该图形','右上角出现圆形'],
    ['setClipCutout','抠像','抠出{素材}中的人物，保留发丝和半透明边缘，让背景透明，先给我看试剪。','人物带有原背景','保留人物并去除背景'],
    ['addCutoutStroke','画笔精修','我已经在{素材}上标记了要保留和擦除的区域，按这些笔画精修抠像边缘。','抠像存在局部误差','按实际笔画修正选区'],
    ['updateClip','色度抠像','去掉{素材}的绿色幕布，保留人物，减轻绿色边缘。','人物与绿幕同在','绿幕变为透明'],
    ['media.erase','AI 消除','消除{素材}中的路人。','图片中有不需要的对象','选择目标后补全所选区域'],
    ['media.cutout','精确抠像','把{素材}中的人物抠出来。','图片中有需要保留的主体','选择主体后保留透明背景'],
    ['setClipStabilize','防抖','给{素材}开启适度防抖，尽量减少画面的额外裁切。','画面有晃动','减轻镜头抖动'],
    ['video.enhancePreview','画质修复预览','先预览{素材}画质修复前后的效果，等我确认后再应用。','原始画质','修复效果预览'],
    ['video.enhance|setClipEnhanced','画质提升','修复{素材}的画质并应用增强结果，保留当前构图和颜色。','画面细节偏软','应用画质增强版本']
  ],
  '声音': [
    ['updateClip','音量','把{素材}的声音调小一点。','原来的音量','适度降低目标片段音量'],
    ['updateClip','静音','让{素材}静音，背景音乐音量保持原样。','该片段有原声','只关闭该片段原声'],
    ['detachAudio','音频分离','把{素材}的原声分离为独立音轨，与视频时间对齐。','声音和画面绑定','原声成为独立音轨'],
    ['reattachAudio','还原原声','把{素材}之前分离的原声重新接回视频。','原声位于独立音轨','原声重新绑定视频'],
    ['setClipVoice|audio.isolate','音频降噪','减轻{素材}原声的环境噪声，保留说话人的原音色。','原声含环境噪声','降低环境噪声'],
    ['audio.separate','人声与伴奏分离','把{素材}的歌声和伴奏分离，保留可分别调节的两份声音。','歌声和伴奏混在一起','获得独立人声与伴奏'],
    ['audio.beats|setMediaBeats','节拍','识别{素材}原声里的节拍并标记，先保留现在的剪辑点。','没有节拍标记','显示检测到的节拍'],
    ['speech.speak','AI 配音','用普通话朗读“欢迎来到我的频道”，从作品开头加入独立音轨。','只有配音文字','生成并加入配音'],
    ['speech.clone','克隆音色','用我授权并上传的参考声音朗读“Today we set off”，添加为独立配音轨。','已有参考声音和英文文案','生成英文参考音色配音']
  ],
  '文字': [
    ['addTextClip|captions.place','添加文字','在{素材}播放期间显示“出发了”，白字，画面底部居中。','没有这行文字','目标片段显示指定文字'],
    ['captions.transcribe','自动字幕','识别{素材}里的普通话，生成带时间轴的字幕，保留原声。','只有说话声音','识别出文字与时间'],
    ['captions.place|placeCaptions','添加字幕','将刚识别的字幕添加到{素材}对应的时间位置，底部居中。','已有识别文字','字幕出现在时间线上'],
    ['setCaptionLook','字幕样式','把字幕设为白字黑描边，底部居中，保持原来的内容和时间。','原来的字幕样式','应用新的统一样式'],
    ['styleTextRange','局部文字样式','把选中文字中的“出发”两个字加粗并改为白色，保留其他文字样式。','整段样式相同','指定文字使用新样式'],
    ['clearTextStyles','清除文字样式','清除选中文字的局部样式，让它统一使用该文字片段的基本样式。','文字有局部格式','恢复统一文字样式'],
    ['updateClip','文字排版','把选中的文字设为苹方，底部居中，行距 1.2，保留原来的文字内容。','原来的文字排版','应用指定字体与行距'],
    ['addFont','添加字体','导入我选择的字体文件，让它出现在作品可选字体中。','字体尚未导入','作品中可选择该字体'],
    ['removeFont','移除字体','移除我指定的已导入字体，先确认哪些文字正在使用它。','作品包含导入字体','确认影响后移除字体']
  ],
  '动画': [
    ['setClipSpeedCurve','曲线变速','让{素材}开头是 1 倍速，中间升到 2 倍速，结尾回到 1 倍速。','整段速度一致','速度随片段进度改变'],
    ['setClipKey','关键帧','让{素材}从 100% 缓缓放大，到片段结束时放大到 125%。','固定缩放','缩放随时间变化'],
    ['clearClipKey','删除关键帧','删除{素材}缩放动画在片段结尾的关键帧，保留其他关键帧。','结尾存在缩放关键帧','删除指定关键帧'],
    ['clearClipKeys','清除属性动画','清除{素材}全部缩放关键帧，保留位置动画。','有缩放动画','只清除缩放动画'],
    ['setEffectKey','特效关键帧','让{素材}已有模糊特效的强度从片段开头的 0 渐变到结尾的 20。','特效强度固定','特效强度逐渐变化'],
    ['clearEffectKey','删除特效关键帧','删除{素材}模糊特效在片段结尾的强度关键帧。','存在该特效关键帧','删除指定特效关键帧'],
    ['clearEffectKeys','清除特效动画','清除{素材}模糊特效的强度动画，保留特效本身。','特效强度随时间变化','清除特效属性动画'],
    ['setMaskKey','蒙版关键帧','让{素材}的圆形蒙版从开头直径 30% 渐渐扩大到结尾 80%。','蒙版大小固定','蒙版逐渐扩大'],
    ['clearMaskKey','删除蒙版关键帧','删除{素材}蒙版宽度在片段结尾的关键帧。','存在该蒙版关键帧','删除指定蒙版关键帧'],
    ['clearMaskKeys','清除蒙版动画','清除{素材}蒙版大小的动画，保留蒙版。','蒙版随时间变化','清除蒙版属性动画'],
    ['updateClip','入场和出场动画','让{素材}开头 0.5 秒淡入，结尾 0.5 秒淡出。','片段直接出现与消失','开头淡入并在结尾淡出']
  ],
  '轨道与工程': [
    ['addTrack','添加轨道','添加一条新的上层轨道，用来放画中画。','只有现有轨道','多出一条空轨道'],
    ['removeTrack','删除轨道','删除我指定的空轨道，有素材时先告诉我会影响哪些片段。','存在目标轨道','确认影响后删除轨道'],
    ['setTrackFlag','轨道状态','将第 2 条轨道静音，保留轨道内的全部片段。','该轨道正常发声','该轨道静音'],
    ['addTimeline','新建时间线','新建一条名为“竖屏版本”的时间线。','只有现有版本','增加独立时间线'],
    ['removeTimeline','删除时间线','删除名为“测试版”的时间线，先让我确认目标。','存在测试时间线','确认后删除指定时间线'],
    ['setTimelineVideo','画幅与帧率','把整条作品裁成竖屏，人物头顶留一点空间。','原来的画幅','竖屏作品'],
    ['setTimelineBackground','画布背景','将当前作品的画布背景设为黑色。','原来的背景','黑色画布背景'],
    ['setTimelineLinkage','片段联动','关闭片段联动，移动视频时让其他轨道的内容留在原处。','关联片段一起移动','关闭关联移动'],
    ['renameTimeline','重命名时间线','把当前时间线重命名为“旅行最终版”。','原时间线名称','使用新的名称'],
    ['selectTimeline','切换时间线','切换到名为“竖屏版本”的时间线继续编辑。','正在编辑当前版本','打开指定时间线'],
    ['moveTimeline','时间线排序','把“旅行最终版”时间线移到列表最前面。','原时间线顺序','调整时间线顺序'],
    ['setCover','作品封面','把当前播放位置的画面设为作品封面。','使用原封面','使用当前帧做封面'],
    ['template.save','保存为模板','将当前作品保存为模板，保留文字样式、排版、音乐和素材槽位。','普通作品','可复用的模板'],
    ['media.quality','成片检查','检查导出视频是否有较暗画面、音轨和预期尺寸。','已生成视频','返回抽样结果和提示'],
    ['export.run','导出','按 1080p、30 帧导出当前作品，保留原声和配乐。','可编辑的作品','生成可播放的视频']
  ],
  '素材与模型': [
    ['addMedia','添加媒体','把我选择的文件导入素材库，等我选好位置后再加入时间线。','文件尚未导入','文件进入素材库'],
    ['removeMedia','移除媒体','从素材库移除我指定的未使用素材，先检查是否有片段引用它。','存在未使用素材','确认引用后移除素材'],
    ['setMediaPlaceholder','素材占位','将我指定的素材标记为可替换的模板占位素材。','普通素材','可替换素材占位'],
    ['fillSlot','填充素材','用新上传的照片填充第 1 个占位槽，沿用这个槽的构图和时长。','空的占位槽','填入照片并保留槽位设置'],
    ['updateMediaPath','重新链接媒体','找到我指定的缺失素材，用我重新选择的原文件恢复链接。','原文件缺失','重新链接素材文件'],
    ['setMediaColorRange','媒体色彩范围','将我指定的视频素材按完整色彩范围解读，先给我预览效果。','原色彩范围设置','预览完整范围解读'],
    ['models.list','查看已安装模型','查看自动字幕、抠像和配音可使用哪些已安装模型。','尚未查看模型','列出真实安装状态'],
    ['models.download','下载能力模型','下载自动字幕需要的中文识别模型，下载完告诉我。','模型尚未安装','模型准备就绪'],
    ['models.delete','移除能力模型','列出已经下载的能力模型，等我选择后删除其中一个。','本地占用模型空间','用户选择后释放空间'],
    ['models.vision','视觉模型','查看本机视觉模型的安装与可用状态。','尚未查看视觉模型','返回真实模型状态']
  ]
};

const projectTools = new Set(['addMedia','removeMedia','setMediaPlaceholder','fillSlot','addClip','addClipAtFirstFree','addClipsInSequence',
  'mergeClips','consolidateClips','addTextClip','placeCaptions','setMediaBeats','addLayerClip','addTransitionClip','addShapeClip','shapes.list','catalogue.list','setCaptionLook',
  'addFont','removeFont','addTrack','removeTrack','setTrackFlag','addTimeline','removeTimeline','setTimelineVideo','setTimelineBackground',
  'setTimelineLinkage','renameTimeline','selectTimeline','moveTimeline','setCover','template.save','export.run','updateMediaPath',
  'setMediaColorRange','models.list','models.download','models.delete','models.vision','speech.speak','speech.clone']);
const videoTools = new Set(['setClipSpeed','setClipSpeedCurve','clips.reverse','clips.freeze','freezeFrame','detachAudio','reattachAudio',
  'setClipVoice','audio.isolate','audio.separate','audio.beats','setMediaBeats','captions.transcribe','captions.place','placeCaptions','setClipStabilize']);

export function concatHelpEntries(tools,material) {
  const byKey = new Map(tools.map(tool=>[tool.op??tool.method,tool]));
  const video = material?.type==='视频';
  const target = material?.label??'第 1 段素材';
  const entries=Object.entries(groups).flatMap(([group,items])=>items.flatMap(([keys,title,prompt,before,after])=>{
    const methods=keys.split('|').filter(key=>byKey.has(key)&&(!material||!projectTools.has(key)));
    if (!methods.length) return [];
    if (material && !video && title!=='添加文字' && (methods.every(key=>videoTools.has(key)) || ['音量','静音'].includes(title))) return [];
    if (material && title==='调整顺序') prompt='把{素材}移到时间线第 0 秒，其他素材留在原来的时间位置。';
    if (material && title==='删除') prompt='删除{素材}，其他素材留在原来的时间位置。';
    if (material && title==='节拍') prompt='识别{素材}原声里的节拍并列出重拍时间，先保留现在的剪辑点。';
    if (!material && title==='时长') prompt='找出有人物出现的片段，告诉我采样画面里看到了什么。';
    return [{group,title,prompt:prompt.replaceAll('{素材}',target),kind:group,before,after,available:true,
      tools:methods.map(key=>byKey.get(key).function.name),
      gesture:title==='画笔精修'?'在抠像面板中涂抹需要修正的区域。':title==='AI 消除'||title==='精确抠像'?'提交后按提示选择画面中的目标。':undefined}];
  }));
  const workflows=[
    [workflowTools[0],'口播去停顿','把{素材}里比较长的停顿剪掉，保留自然换气。','有明显的口播停顿','只剪掉识别到的长停顿',true],
    [workflowTools[1],'自动卡点','让主画面的切镜跟着背景音乐卡点。','配乐与切点不同步','把切点对齐到附近节拍',false],
    [workflowTools[2],'智能压低配乐','有人说话时压低背景音乐，说完再恢复。','背景音乐盖过讲话','讲话清楚，间隙保留音乐',false],
    [workflowTools[3],'跟随主体转竖屏','把作品转成竖屏，画面跟着主要人物移动。','横屏画面','人物随竖屏构图移动',false],
    [highlightTools[0],'长视频剪精华','从{素材}挑两段讲得完整的内容，加字幕并保存成两个草稿。','完整口播','每个观点变成可编辑的短片',true]
  ].filter(([, , , , ,selected])=>!material || video && selected).map(([tool,title,prompt,before,after])=>({
    group:'剪镜头',kind:'剪镜头',title,prompt:prompt.replaceAll('{素材}',target),
    before,after,available:true,tools:tool===highlightTools[0] ? highlightTools.map(item=>item.function.name) : [tool.function.name]
  }));
  return [...workflows,...entries];
}
