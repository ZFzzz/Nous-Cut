import { writeFile } from 'node:fs/promises';
import { join } from 'node:path';

export const defaults = {resolution:1080,fps:30,bitrate:'recommended',hdr:false,enhance:false};
const resolutions = [480,720,1080,1440,2160];
const rates = [24,25,30,50,60,120];
const quality = {low:.65,recommended:1,high:1.55};

export function exportSettings(data,enhancementAvailable = false) {
  if (!data || !resolutions.includes(data.resolution) || !rates.includes(data.fps) ||
      !Object.hasOwn(quality,data.bitrate) || typeof data.hdr !== 'boolean' || typeof data.enhance !== 'boolean') {
    throw new Error('请选择有效的导出设置。');
  }
  if (data.enhance && !enhancementAvailable) throw new Error('当前服务尚未接入可用的 AI 超清模型。');
  const {resolution,fps,bitrate,hdr,enhance} = data;
  return {resolution,fps,bitrate,hdr,enhance};
}

export function exportSpec(settings, canvas) {
  const scale = settings.resolution / Math.min(canvas.width,canvas.height);
  const width = Math.max(2,Math.round(canvas.width*scale/2)*2);
  const height = Math.max(2,Math.round(canvas.height*scale/2)*2);
  const kbps = Math.max(600,Math.round(6000*(width*height/2073600)**.75*(settings.fps/30)**.58*quality[settings.bitrate]/100)*100);
  return {...settings,width,height,kbps};
}

const clamp = value => Math.max(0,Math.min(1,value));
const linear709 = v => v < .081 ? v/4.5 : ((v+.099)/1.099)**(1/.45);
const encode709 = v => v < .018 ? 4.5*v : 1.099*v**.45-.099;
const linearHLG = v => v <= .5 ? v*v/3 : (Math.exp((v-.55991073)/.17883277)+.28466892)/12;
const encodeHLG = v => v <= 1/12 ? Math.sqrt(3*v) : .17883277*Math.log(12*v-.28466892)+.55991073;
const linearPQ = value => {
  const v = value**(32/2523);
  return (Math.max(0,v-3424/4096)/(2413/128-2392*v/128))**(16384/2610);
};
const to2020 = [[.6274,.3293,.0433],[.0691,.9195,.0114],[.0164,.088,.8956]];
const to709 = [[1.6605,-.5876,-.0729],[-.1246,1.1329,-.0083],[-.0182,-.1006,1.1187]];
const matrix = (rgb, rows) => rows.map(row => row.reduce((sum,value,index) => sum+value*rgb[index],0));

export function isHDR(color) { return ['arib-std-b67','smpte2084'].includes(color?.transfer); }

function adapt(rgb, source, hdr) {
  if (!isHDR(source)) {
    const linear = rgb.map(linear709);
    const luma = .2126*linear[0]+.7152*linear[1]+.0722*linear[2];
    return matrix(linear,to2020).map(value => encodeHLG(clamp(value*(.23+.30*luma**3))));
  }
  const linear = rgb.map(source.transfer === 'smpte2084' ? value => linearPQ(value)*10 : linearHLG);
  if (hdr) return linear.map(value => encodeHLG(clamp(value)));
  const luma = .2627*linear[0]+.678*linear[1]+.0593*linear[2];
  return matrix(linear,to709).map(value => encode709(clamp(value*3/(1+2*luma))));
}

async function colorLUT(path, source, hdr) {
  const size = 33;
  const lines = ['LUT_3D_SIZE ' + size];
  for (let b=0; b<size; b++) for (let g=0; g<size; g++) for (let r=0; r<size; r++) {
    lines.push(adapt([r,g,b].map(value => value/(size-1)),source,hdr)
      .map(value => clamp(value).toFixed(6)).join(' '));
  }
  await writeFile(path,lines.join('\n'));
}

// Feed the lookup table full-range RGB in the source's encoded transfer.
export async function colorFilter(source, hdr, work, file = 'export.cube') {
  const sourceHDR = isHDR(source);
  if ((!sourceHDR && !hdr) || (hdr && source?.transfer === 'arib-std-b67')) return '';
  await colorLUT(join(work,file),source,hdr);
  const matrix = sourceHDR ? 'bt2020' : 'auto';
  return `scale=in_color_matrix=${matrix}:out_range=pc,format=gbrp16le,lut3d=file=${file},`;
}

export function encoding(spec) {
  if (!spec) return ['-c:v','libx264','-preset','ultrafast','-pix_fmt','yuv420p'];
  const {hdr,kbps} = spec;
  const codec = hdr ? ['-c:v','libx265','-preset','ultrafast','-x265-params','log-level=error','-tag:v','hvc1'] :
    ['-c:v','libx264','-preset','veryfast'];
  return [...codec,'-pix_fmt',hdr?'yuv420p10le':'yuv420p','-b:v',kbps+'k','-maxrate',Math.round(1.5*kbps)+'k',
    '-bufsize',Math.round(2*kbps)+'k','-color_trc',hdr?'arib-std-b67':'bt709','-colorspace',hdr?'bt2020nc':'bt709',
    '-color_primaries',hdr?'bt2020':'bt709','-color_range','tv'];
}
