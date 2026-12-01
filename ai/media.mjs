import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { join } from 'node:path';
import { writeFile } from 'node:fs/promises';
import { colorFilter, encoding, isHDR } from './export.mjs';
import { enhanceVideo } from './enhance.mjs';

const exec = promisify(execFile);
const formats = 'mov,matroska,webm,avi,mpegts,mpeg,mp3,aac,wav,ogg,flac,jpeg_pipe,png_pipe,webp_pipe,gif';
const input = ['-protocol_whitelist','file,pipe','-format_whitelist',formats];
const audioEncoding = ['-c:a','aac','-ar','48000','-ac','2'];
const run = (file, args, options) => exec(file,args,{timeout:120000,maxBuffer:12*1024*1024,...options});
const ffmpeg = (args, options) => run('ffmpeg',['-nostdin','-hide_banner','-y',...args],options);

export async function inspect(path) {
  const {stdout} = await run('ffprobe',['-v','error',...input,'-show_entries',
    'format=duration,format_name:stream=codec_type,width,height,color_transfer,color_space,color_primaries:stream_side_data=rotation','-of','json',path]);
  const data = JSON.parse(stdout);
  const video = data.streams?.find(stream => stream.codec_type === 'video');
  const format = data.format?.format_name;
  const imageExtension = {jpeg_pipe:'jpg',png_pipe:'png',webp_pipe:'webp'}[format];
  const audio = data.streams?.some(stream => stream.codec_type === 'audio') ?? false;
  const rotation = Math.abs(video?.side_data_list?.[0]?.rotation ?? 0);
  return {
    kind: imageExtension ? 'image' : video ? 'video' : audio ? 'audio' : 'unknown',
    imageExtension,
    duration: Number(data.format?.duration) || 0,
    width: (rotation % 180 === 90 ? video?.height : video?.width) ?? 0,
    height: (rotation % 180 === 90 ? video?.width : video?.height) ?? 0,
    audio,color:video ? {transfer:video.color_transfer,matrix:video.color_space,primaries:video.color_primaries} : undefined
  };
}

export async function stripAudio(source, output) {
  await ffmpeg(['-loglevel','error',...input,'-i',source,'-map','0:v:0','-c:v','copy',output]);
}

function sourceCrop({scale,x,y}) {
  return `crop=w='max(2,floor(iw/${scale}/2)*2)':h='max(2,floor(ih/${scale}/2)*2)':x='(iw-ow)*${x/100}':y='(ih-oh)*${y/100}'`;
}

export async function cropTemplateSource(asset,crop,output) {
  const args = asset.kind === 'image' ? ['-frames:v','1','-c:v','png','-update','1'] :
    ['-c:v','libx264','-crf','16','-preset','fast','-movflags','+faststart'];
  await ffmpeg(['-loglevel','error',...input,'-i',asset.path,'-vf',sourceCrop(crop),'-an',...args,output]);
}

export async function thumbnail(path, at, output) {
  const {stdout} = await ffmpeg(['-loglevel','error','-ss',String(at),...input,'-i',path,
    '-vf','scale=360:360:force_original_aspect_ratio=decrease','-frames:v','1','-an',
    '-f','image2pipe','-vcodec','mjpeg','pipe:1'],{encoding:'buffer',timeout:20000});
  if (!stdout.length) throw new Error('无法读取画面。');
  if (output) await writeFile(output,stdout);
  return stdout;
}

export async function scan(path, duration) {
  const cuts = await sceneCuts(path,duration,.30);
  const times = [0,...(cuts.length ? cuts : await sceneCuts(path,duration,.20))];
  if (times.length > 30) throw new Error('镜头超过 30 个，请先截取要参考的一段。');
  times.push(Math.round(duration * 1000));
  return times.slice(0,-1).map((start,i) => ({start,duration:times[i+1]-start}));
}

async function sceneCuts(path, duration, threshold) {
  const {stderr} = await ffmpeg(['-loglevel','info',...input,'-i',path,'-an',
    '-vf',`scale=320:-2,format=rgb24,select='gt(scene,${threshold})',showinfo`,'-f','null','-'],{timeout:70000});
  const end = Math.round(duration * 1000);
  const times = [];
  for (const match of stderr.matchAll(/pts_time:([\d.]+)/g)) {
    const at = Math.round(Number(match[1]) * 1000);
    if (at - (times.at(-1) ?? 0) >= 350 && end - at >= 250) times.push(at);
  }
  return times;
}

export function canvas(width, height) {
  const scale = Math.min(720 / Math.min(width,height),1280 / Math.max(width,height),1);
  return {width:Math.max(2,Math.round(width*scale/2)*2),height:Math.max(2,Math.round(height*scale/2)*2)};
}

function keyframeExpression(frames, name, fps, fallback) {
  if (!frames?.length) return String(fallback);
  let expression = String(frames.at(-1)[name]);
  for (let index=frames.length-2; index>=0; index--) {
    const current = frames[index];
    const next = frames[index+1];
    const from = current.at*fps;
    const to = next.at*fps;
    expression = `if(lt(on,${to}),${current[name]}+(${next[name]-current[name]})*max(0,on-${from})/(${to-from}),${expression})`;
  }
  return expression;
}

function colorTags(hdr) {
  return hdr ? 'setparams=color_primaries=bt2020:color_trc=arib-std-b67:colorspace=bt2020nc:range=limited' :
    'setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=limited';
}

export async function transcodeExport(source, output, work, spec) {
  const {color,width:sourceWidth,height:sourceHeight} = await inspect(source);
  const transform = await colorFilter(color,spec.hdr,work);
  const matrix = spec.hdr ? 'bt2020' : 'bt709';
  const filters = transform + `scale=${spec.width}:${spec.height}:flags=lanczos:out_color_matrix=${matrix}:out_range=tv,setsar=1,fps=${spec.fps},${colorTags(spec.hdr)}`;
  const options = [...encoding(spec),'-c:a','copy','-movflags','+faststart+write_colr',output];
  if (spec.enhance) {
    const scale = Math.min(1,Math.sqrt(518400/(sourceWidth*sourceHeight)));
    const width = Math.max(2,Math.round(sourceWidth*scale/2)*2);
    const height = Math.max(2,Math.round(sourceHeight*scale/2)*2);
    const sourceMatrix = isHDR(color) ? 'bt2020nc' : 'bt709';
    const decode = [...input,'-i',source,'-map','0:v:0','-vf',
      `scale=${width}:${height}:flags=lanczos:out_range=tv,fps=${spec.fps}`,'-pix_fmt','yuv420p10le','-f','rawvideo','pipe:1'];
    const encode = ['-filter_threads','1','-f','rawvideo','-pixel_format','yuv420p10le',
      '-video_size',`${2*width}x${2*height}`,'-framerate',String(spec.fps),
      '-colorspace',sourceMatrix,'-color_range','tv','-i','pipe:0',...input,'-i',source,
      '-vf',filters,'-map','0:v:0','-map','1:a:0?',...options];
    await enhanceVideo(work,decode,width,height,encode);
    return;
  }
  await ffmpeg(['-loglevel','error','-filter_threads','1',...input,'-i',source,'-vf',filters,
    '-map','0:v:0','-map','0:a:0?',...options],{cwd:work,timeout:600000});
}

export async function render(project, assets, work, output, overlays, spec) {
  const {width,height} = spec ?? project.canvas;
  const fps = spec?.fps ?? 30;
  const segments = [];
  let duration = 0;
  for (const [index,shot] of project.shots.entries()) {
    const asset = assets.get(shot.asset);
    const seconds = Math.max(1,Math.round(shot.duration*fps/1000))/fps;
    duration += seconds;
    const frozen=shot.freezeAt !== undefined;
    const reversed=Boolean(shot.reverse && !frozen);
    const start = frozen ? shot.freezeAt : (shot.offset ?? 0) / 1000;
    const still = asset.kind === 'image';
    const speed=shot.speed ?? 1;
    const padding = still || frozen ? seconds : Math.max(0,seconds-(asset.duration-start)/speed);
    const overlay = overlays[index];
    const inset = shot.pictureInPicture;
    const insetAsset = assets.get(inset?.asset);
    const hdr = Boolean(spec?.hdr);
    const color = await colorFilter(asset.color,hdr,work,'input.cube');
    const matrix = hdr ? 'bt2020' : 'bt709';
    const zoom = keyframeExpression(shot.keyframes,'zoom',fps,shot.zoom ?? 1);
    const anchorX = keyframeExpression(shot.keyframes,'x',fps,50);
    const anchorY = keyframeExpression(shot.keyframes,'y',fps,50);
    const camera = zoom === '1' ? '' : `,zoompan=z='${zoom}':x='(iw-iw/zoom)*(${anchorX})/100':y='(ih-ih/zoom)*(${anchorY})/100':d=1:s=${width}x${height}:fps=${fps}`;
    const extraFrames = Math.max(1/fps,.04);
    const pixel = hdr ? 'yuv420p10le' : 'yuv420p';
    const crop = shot.crop ? sourceCrop(shot.crop) + ',' : '';
    const preset={warm:'colorbalance=rs=.07:bs=-.06',cool:'colorbalance=rs=-.06:bs=.08',mono:'hue=s=0',film:'eq=contrast=1.12:saturation=.68'}[shot.filter];
    const maskSize=(shot.mask?.size??80)/100;
    const mask=shot.mask?.shape==='circle' ?
      "geq=lum='if(lte(pow((X-W/2)/(min(W,H)*"+maskSize+"/2),2)+pow((Y-H/2)/(min(W,H)*"+maskSize+"/2),2),1),lum(X,Y),16)':cb='if(lte(pow((X-W/2)/(min(W,H)*"+maskSize+"/2),2)+pow((Y-H/2)/(min(W,H)*"+maskSize+"/2),2),1),cb(X,Y),128)':cr='if(lte(pow((X-W/2)/(min(W,H)*"+maskSize+"/2),2)+pow((Y-H/2)/(min(W,H)*"+maskSize+"/2),2),1),cr(X,Y),128)'" :
      shot.mask?.shape==='rectangle' ? "drawbox=x=0:y=0:w=iw*(1-"+maskSize+")/2:h=ih:color=black:t=fill,drawbox=x=iw*(1+"+maskSize+")/2:y=0:w=iw*(1-"+maskSize+")/2:h=ih:color=black:t=fill,drawbox=x=0:y=0:w=iw:h=ih*(1-"+maskSize+")/2:color=black:t=fill,drawbox=x=0:y=ih*(1+"+maskSize+")/2:w=iw:h=ih*(1-"+maskSize+")/2:color=black:t=fill" : '';
    const visual = [
      preset,shot.sharpness ? 'unsharp=5:5:'+(shot.sharpness*1.5) : '',mask,
      shot.brightness!==undefined || shot.contrast!==undefined || shot.saturation!==undefined ?
        'eq=brightness='+ (shot.brightness??0)+':contrast='+(shot.contrast??1)+':saturation='+(shot.saturation??1) : '',
      shot.opacity!==undefined && shot.opacity!==100 ? 'lutrgb=r=val*'+shot.opacity/100+':g=val*'+shot.opacity/100+':b=val*'+shot.opacity/100 : '',
      shot.fadeIn ? 'fade=t=in:st=0:d='+Math.min(shot.fadeIn,seconds) : '',
      shot.fadeOut ? 'fade=t=out:st='+Math.max(0,seconds-shot.fadeOut)+':d='+Math.min(shot.fadeOut,seconds) : ''
    ].filter(Boolean);
    const stabilization=shot.stabilize && !frozen ? ',deshake=rx='+Math.max(16,Math.round(shot.stabilize*4)*16)+':ry='+Math.max(16,Math.round(shot.stabilize*4)*16) : '';
    const finish = visual.length ? ','+visual.join(',') : '';
    const filters = [`[0:v]${color}${crop}${reversed?'trim=duration='+Math.min(seconds*speed,Math.max(.04,asset.duration-start))+',':''}setpts=PTS/${speed},${frozen?'trim=end_frame=1,':''}scale=${width}:${height}:flags=lanczos:force_original_aspect_ratio=increase:force_divisible_by=2:out_color_matrix=${matrix}:out_range=tv,crop=${width}:${height},setsar=1,fps=${fps},tpad=stop_mode=clone:stop_duration=${(padding+extraFrames).toFixed(4)},format=${pixel}${stabilization}${reversed?',trim=duration='+seconds+',reverse,setpts=PTS-STARTPTS':''}${camera}${finish}[base]`];
    const extras = [];
    let picture = '[base]';
    let stream = 2;
    if (insetAsset) {
      extras.push(...input,'-i',insetAsset.path);
      const insetColor = await colorFilter(insetAsset.color,hdr,work,'inset.cube');
      const insetWidth = Math.max(2,Math.round(width*inset.size/200)*2);
      const insetHeight = Math.max(2,Math.round(height*inset.size/200)*2);
      const from = inset.start;
      const to = Math.min(seconds,inset.end);
      const padding = Math.max(0,to-from-(insetAsset.duration || 0));
      const x = `(W-w)*${inset.x/100}`;
      const y = `(H-h)*${inset.y/100}`;
      filters.push(`[${stream++}:v]${insetColor}scale=${insetWidth}:${insetHeight}:force_original_aspect_ratio=decrease:force_divisible_by=2:out_color_matrix=${matrix}:out_range=tv,setsar=1,fps=${fps},tpad=stop_mode=clone:stop_duration=${padding+extraFrames},trim=duration=${Math.max(extraFrames,to-from)},setpts=PTS-STARTPTS+${from}/TB[inset]`);
      filters.push(`${picture}[inset]overlay=x=${x}:y=${y}:format=${hdr ? 'yuv420p10' : 'yuv420'}:eof_action=pass:enable='gte(t,${from})*lt(t,${to})'[pip]`);
      picture = '[pip]';
    }
    if (overlay) {
      extras.push('-i',overlay);
      if (hdr) {
        await colorFilter(null,true,work,'caption.cube');
        filters.push(`[${stream}:v]scale=${width}:${height},format=gbrap16le,lut3d=file=caption.cube,scale=out_color_matrix=bt2020:out_range=tv,format=yuva420p10le[caption]`);
      } else {
        filters.push(`[${stream}:v]scale=${width}:${height}[caption]`);
      }
      filters.push(`${picture}[caption]overlay=0:0:format=${hdr ? 'yuv420p10' : 'yuv420'}[captioned]`);
      picture = '[captioned]';
    }
    if (spec) {
      filters.push(`${picture}${colorTags(hdr)}[tagged]`);
      picture = '[tagged]';
    }
    const tempo = speed < .5 ? 'atempo=0.5,atempo='+speed/.5+',' :
      speed > 2 ? 'atempo=2,atempo='+speed/2+',' : 'atempo='+speed+',';
    filters.push(!frozen && !reversed && asset.audio && shot.volume > 0 ? '[0:a]'+(shot.denoise?'afftdn=nr='+(6+shot.denoise*24)+',':'')+tempo+'volume=' + shot.volume/100 + ',apad[a]' : '[1:a]anull[a]');
    const part = join(work,'shot-' + index + '.mp4');
    await ffmpeg(['-loglevel','error',...(still ? [] : ['-ss',String(start)]),
      ...input,'-i',asset.path,'-f','lavfi','-i','anullsrc=r=48000:cl=stereo',...extras,
      '-filter_complex_threads','1','-filter_complex',filters.join(';'),'-map',picture,'-map','[a]',
      '-t',String(seconds),...encoding(spec),...audioEncoding,part],{cwd:work,timeout:600000});
    segments.push(`file shot-${index}.mp4\nduration ${seconds.toFixed(9)}`);
  }
  const list = join(work,'segments.txt');
  await writeFile(list,segments.join('\n'));
  const music = assets.get(project.music?.asset);
  const soundInputs=[];
  const soundFilters=[];
  const mix=['[0:a]'];
  if (music) {
    soundInputs.push('-stream_loop','-1',...input,'-i',music.path);
    soundFilters.push('[1:a]volume='+project.music.volume/100+'[music]');
    mix.push('[music]');
  }
  let stream=music?2:1;
  for (const clip of project.audioClips??[]) {
    const asset=assets.get(clip.asset);
    if (!asset?.audio || clip.start/1000>=duration || !clip.volume) continue;
    const speed=clip.speed??1;
    const tempo=speed<.5?'atempo=.5,atempo='+speed/.5:speed>2?'atempo=2,atempo='+speed/2:'atempo='+speed;
    const label='extra'+stream;
    soundInputs.push('-ss',String(clip.offset/1000),...input,'-i',asset.path);
    soundFilters.push('['+stream+':a]'+(clip.denoise?'afftdn=nr='+(6+clip.denoise*24)+',':'')+tempo+',atrim=duration='+clip.duration/1000+',asetpts=PTS-STARTPTS,volume='+clip.volume/100+',adelay='+clip.start+':all=1['+label+']');
    mix.push('['+label+']');
    stream++;
  }
  const musicArgs = mix.length>1 ? [...soundInputs,'-filter_complex',
    [...soundFilters,mix.join('')+'amix=inputs='+mix.length+':duration=first:normalize=0,alimiter[a]'].join(';'),
    '-map','0:v','-map','[a]','-c:v','copy','-c:a','aac','-t',String(duration)] : ['-c','copy'];
  await ffmpeg(['-loglevel','error','-f','concat','-safe','1','-i',list,...musicArgs,'-movflags','+faststart+write_colr',output]);
}

export async function restoreReferenceAudio(picture, source, output) {
  await ffmpeg(['-loglevel','error',...input,'-i',picture,...input,'-i',source,
    '-map','0:v:0','-map','1:a:0?','-c:v','copy','-c:a','aac','-movflags','+faststart',output]);
}

export async function readBeatAudio(asset, offset, duration) {
  const {stdout}=await ffmpeg(['-loglevel','error','-ss',String(offset),...input,'-i',asset.path,
    '-t',String(duration),'-vn','-ac','1','-ar','8000','-f','s16le','pipe:1'],{encoding:'buffer'});
  return new Int16Array(stdout.buffer,stdout.byteOffset,Math.floor(stdout.byteLength/2));
}
