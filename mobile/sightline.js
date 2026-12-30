/* Sightline additions to the editor: date stamp, Specs frame, frame presets. GPL-3.0.
 * Loaded in <head>: defines functions only. drawBorderLayers (chromasmith-22.html) calls the two
 * draw functions, so preview and full-size export are the same code. */
const SL_STAMP_COLORS={amber:'#ffa629',red:'#ff3b30',white:'#f6f5f0'};
const slEl=id=>document.getElementById(id);

function slStampParams(){
  if(!slEl('tg-stamp')?.classList.contains('on'))return null;
  return{fmt:slEl('sel-stamp-fmt').value,pos:slEl('sel-stamp-pos').value,col:slEl('sel-stamp-col').value,size:+slEl('sl-stamp-sz').value||100};
}
// The photo's date as [yyyy, mm, dd]: the user's override, else what the camera recorded. Never today's date.
function slDate(it){
  const m=/^(\d{4})[:\-](\d\d)[:\-](\d\d)/.exec(it?.stampDate||it?.exif?.date||'');
  return m&&+m[1]?m.slice(1):null;
}

// Seven-segment digits drawn as paths: no font to bundle, identical on every device.
//   segments: a top, b top right, c bottom right, d bottom, e bottom left, f top left, g middle
const SL_SEG=['abcdef','bc','abged','abgcd','fgbc','afgcd','afgedc','abc','abcdefg','abcdfg'];
function slStampDraw(x,P,it,rx,ry,rw,rh){
  const s=P.stamp,date=s&&slDate(it);if(!date)return;
  const [Y,M,D]=date,y="'"+Y.slice(2);
  const text=s.fmt==='mdy'?M+' '+D+' '+y:s.fmt==='dmy'?D+' '+M+' '+y:y+' '+M+' '+D;
  const h=Math.min(rw,rh)*.036*s.size/100,w=h*.54,t=h*.13,gap=h*.2;
  const adv=c=>c===' '?h*.34:c==="'"?t+gap:w+gap;
  const width=[...text].reduce((n,c)=>n+adv(c),0)-gap,margin=Math.min(rw,rh)*.055
    +(typeof filmLayerSize==='function'&&P.b1?filmLayerSize(P,P.b1,rw)+filmLayerSize(P,P.b2,rw):0); // film frames lie on the photo: stay inside them
  let px=s.pos[1]==='l'?rx+margin:rx+rw-margin-width;
  const py=s.pos[0]==='t'?ry+margin:ry+rh-margin-h;
  const color=SL_STAMP_COLORS[s.col]||SL_STAMP_COLORS.amber;
  x.save();
  x.fillStyle=color;x.shadowColor=color;x.shadowBlur=h*.3;
  const half=(h-t)/2;
  const bar=(ox,oy,len,across)=>{ // one segment: a bar with pointed ends
    const k=t/2,g=t*.12;x.beginPath();
    const pt=(a,b)=>{const X=across?ox+a:ox+b,Yy=across?oy+b:oy+a;x.lineTo(X+(py+h-Yy)*.07,Yy);}; // slight lean
    pt(g,k);pt(g+k,0);pt(len-g-k,0);pt(len-g,k);pt(len-g-k,t);pt(g+k,t);x.closePath();x.fill();
  };
  for(const c of text){
    if(c==="'")bar(px,py,h*.32,false);
    else if(c!==' ')for(const seg of SL_SEG[+c]){
      if(seg==='a')bar(px,py,w,true);
      else if(seg==='g')bar(px,py+half,w,true);
      else if(seg==='d')bar(px,py+h-t,w,true);
      else bar(seg==='b'||seg==='c'?px+w-t:px,seg==='f'||seg==='b'?py:py+half,half+t,false);
    }
    px+=adv(c);
  }
  x.restore();
}

// Only what the file really says. Unknown values are left out.
function slSpecs(it){
  const e=it?.exif||{},make=(e.make||'').trim(),model=(e.model||'').trim();
  const camera=model.toLowerCase().startsWith(make.split(' ')[0].toLowerCase())?model:(make+' '+model).trim();
  const ev=Math.round((e.ev||0)*10)/10;
  const title=camera||e.lens||'';
  const details=[camera?e.lens:'',e.focalLen,e.aperture,e.shutter,e.iso,e.zoom,ev?(ev>0?'+':'')+ev+' EV':''].filter(v=>v&&!/^(0mm|f\/0\.0|ISO 0)$/.test(v)).join('  ·  ');
  const d=slDate(it);
  return{title,details,date:d?d.join('.'):''};
}
// Text in the bottom band (rx, ry, rw, bh) of a Specs frame.
function slSpecsDraw(x,it,band,rx,ry,rw,bh){
  const {title,details,date}=slSpecs(it),n=parseInt(String(band).slice(1),16);
  const ink=(.299*(n>>16&255)+.587*(n>>8&255)+.114*(n&255))>140?'#151515':'#f4f3ef';
  const font=(weight,size)=>weight+' '+size+'px -apple-system, system-ui, "Segoe UI", Roboto, sans-serif';
  const big=bh*.3,small=bh*.22,mid=ry+bh/2,two=title&&details;
  x.save();x.fillStyle=ink;x.textBaseline='middle';x.textAlign='left';
  let dateW=0;
  if(date){x.font=font(500,small);dateW=x.measureText(date).width;x.textAlign='right';x.globalAlpha=.7;x.fillText(date,rx+rw,mid);x.textAlign='left';x.globalAlpha=1;}
  const room=rw-(dateW?dateW+big:0);
  if(title){x.font=font(700,big);x.fillText(title,rx,two?mid-bh*.15:mid,room);}
  if(details){x.font=font(400,small);x.globalAlpha=.68;x.fillText(details,rx,two?mid+bh*.17:mid,room);}
  x.restore();
}

// ---- Frame presets (film: one clean scan; "All scans" mixes in very ragged ones). They only move the existing Border controls, so recipes and undo need nothing new.
const SL_FRAMES={white:['plain','#ffffff',4,0],paper:['plain','#f1ead9',5,45],black:['plain','#000000',4,0],film:['film','#000000',5,0,'22'],specs:['specs','#ffffff',9,0]};
async function slFrame(name){
  const on=slEl('tg-borders').classList.contains('on');
  if(name==='none'){if(on)toggleFX('borders');fxUpdate();return;}
  if(name==='film')await filmEdgeManifest(); // fills the Source list
  const [type,color,size,grain,src]=SL_FRAMES[name];
  const set=(id,v)=>{const el=slEl(id);if(!el)return;el.value=v;el._chipsRender?.();if(el.type==='range'&&typeof fxPaintSlider==='function')fxPaintSlider(el);};
  set('sel-b1-type',type);set('sel-b1-src',src||'all');set('cl-b1',color);set('sl-b1-t',size);set('sl-b1-g',grain);set('sel-b2-type','plain');set('sl-b2-t',0);set('sl-b2-g',0);
  if(!on)toggleFX('borders');
  borderTypeChanged();
}

// ---- Date stamp controls. The date belongs to the photo (it.stampDate), not to the shared settings.
function slStampDate(v){const it=curItem();if(it){it.stampDate=v;fxUpdate();slStampSync();}}
function slStampSync(){
  const i=slEl('in-stamp-date');if(!i)return;
  const it=typeof curItem==='function'?curItem():null,d=slDate(it),v=d?d.join('-'):'';
  if(i.value!==v&&document.activeElement!==i)i.value=v;
  const none=slEl('stamp-nodate');if(none)none.hidden=!it||!!d;
}

if(window.webkit?.messageHandlers?.sightline)document.documentElement.classList.add('sl-app'); // inside the iPhone app: scans exist
