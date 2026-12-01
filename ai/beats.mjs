// Estimate beat positions from actual audio energy changes.
export function beatTimes(samples, sampleRate = 8000) {
  const window = Math.round(sampleRate * .025);
  const energy = [];
  for (let start = 0; start + window <= samples.length; start += window) {
    let power = 0;
    for (let index = start; index < start + window; index++) power += (samples[index]/32768)**2;
    energy.push(Math.sqrt(power/window));
  }
  const onsets = energy.map((value,index) => Math.max(0,value-(energy[index-1]??0)));
  const beats = [];
  for (let index=2; index<onsets.length-2; index++) {
    const start=Math.max(0,index-20);
    const local=onsets.slice(start,index);
    const mean=local.reduce((sum,value)=>sum+value,0)/Math.max(1,local.length);
    if (energy[index]<.008 || onsets[index]<Math.max(.006,mean*2.5) ||
      onsets[index]<onsets[index-1] || onsets[index]<onsets[index+1]) continue;
    const at=index*window/sampleRate;
    if (at-(beats.at(-1)??-1)>=.18) beats.push(Math.round(at*1000)/1000);
  }
  return beats;
}

export async function resolveBeatMarkers(project, assets, readAudio) {
  for (const shot of project.shots) {
    if (shot.beats !== null) continue;
    const asset=assets.get(shot.asset);
    const duration=shot.duration/1000;
    const rate=shot.speed??1;
    const samples=await readAudio(asset,(shot.offset??0)/1000,Math.min(duration*rate,120));
    shot.beats=beatTimes(samples).map(at=>at/rate).filter(at=>at<duration);
  }
  return project;
}
