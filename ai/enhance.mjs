import { execFile, spawn } from 'node:child_process';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { pipeline } from 'node:stream/promises';
import { fileURLToPath } from 'node:url';

const supportDir = join(homedir(),'Library','Application Support','Nous Cut');
const python = process.env.NOUS_CUT_PYTHON || join(supportDir,'enhance-runtime','bin','python');
const script = fileURLToPath(new URL('./enhance.py',import.meta.url));
const model = fileURLToPath(new URL('./models/fsrcnn-x2.onnx',import.meta.url));

export const enhancementAvailable = new Promise(resolve => {
  execFile(python,['-c','import onnxruntime as ort; import sys; ort.InferenceSession(sys.argv[1], providers=["CPUExecutionProvider"])',model],
    {timeout:15000,windowsHide:true},error => resolve(!error));
});

export async function enhanceVideo(work, decodeArgs, width, height, encodeArgs) {
  const controller = new AbortController();
  const signal = AbortSignal.any([controller.signal,AbortSignal.timeout(1200000)]);
  const processes = [];
  const process = (binary,args,stdin,stdout) => {
    const child = spawn(binary,args,{cwd:work,stdio:[stdin,stdout,'pipe'],signal,killSignal:'SIGKILL',windowsHide:true});
    let stderr = '';
    child.stderr.on('data',data => { stderr = (stderr + data).slice(-3000); });
    processes.push(new Promise((resolve,reject) => {
      child.once('close',code => {
        if (code === 0) resolve();
        else reject(new Error(stderr || 'Video enhancement ended unexpectedly.'));
      });
      child.once('error',reject);
    }));
    return child;
  };
  const ffmpeg = ['-hide_banner','-nostdin','-loglevel','error','-y'];
  const input = process('ffmpeg',[...ffmpeg,...decodeArgs],'ignore','pipe');
  const inference = process(python,[script,model,String(width),String(height)],'pipe','pipe');
  const output = process('ffmpeg',[...ffmpeg,...encodeArgs],'pipe','ignore');
  try {
    await Promise.all([...processes,pipeline(input.stdout,inference.stdin),pipeline(inference.stdout,output.stdin)]);
  } catch (error) {
    controller.abort();
    throw new Error('AI 超清未能完成。可关闭超清导出，或降低分辨率和帧率后重试。',{cause:error});
  } finally {
    await Promise.allSettled(processes);
  }
}
