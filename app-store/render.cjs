// Render local layouts only. No App Store credentials, network, simulator or build.
const fs = require('node:fs')
const path = require('node:path')
const { chromium } = require('playwright')
const captions = require('./captions.json')
const [source, output, device = 'iphone'] = process.argv.slice(2)
if (!source || !output || !['iphone', 'ipad'].includes(device))
  throw Error('node render.cjs <raw capture folder> <output folder> [iphone|ipad]')
const tablet = device === 'ipad'
const width = tablet ? 2064 : 1320
const height = tablet ? 2752 : 2868
const scenes = [
  ['sua-row-seven', 'Sua', '#f9b9df', '#65307f'],
  ['vivienne-the-useless-key', 'Vivienne', '#ffe3b2', '#8f4a32'],
  ['odette-a-little-crooked', 'Odette', '#eccaff', '#584281']
]
async function render(){
  const browser = await chromium.launch(process.env.CHROMIUM_PATH ? {executablePath:process.env.CHROMIUM_PATH} : {})
  try {
    const p = await browser.newPage({viewport:{width,height},offline:true})
    for (const [i,[slug,name,tint,glow]] of scenes.entries()) {
      const raw = fs.readFileSync(path.join(source,slug+'-replay-q1.png'))
      const aspect = raw.readUInt32BE(16)/raw.readUInt32BE(20)
      if (tablet ? Math.abs(aspect-0.75) > .03 : aspect > .5 || aspect < .44)
        throw Error('Incorrect device aspect ratio for '+slug)
      await p.setContent(`<!DOCTYPE html><meta charset="utf-8">
        <style>
        *{box-sizing:border-box}
        body{margin:0;height:100vh;background:
          radial-gradient(ellipse at 50% 40%,${glow} 0%,transparent 69%),
          linear-gradient(163deg,#191124,#0b0612 76%);text-align:center;color:white;
          font-family:"Noto Sans",sans-serif}
        header{height:13.5vh;display:flex;align-items:center;justify-content:center;flex-direction:column;gap:1.2vh}
        .brand{display:flex;align-items:center;gap:32px;color:${tint};font:500 1.55vh "Noto Serif",serif;letter-spacing:.22em}
        .brand:before,.brand:after{content:"";width:3.6vh;height:2px;background:linear-gradient(90deg,transparent,currentColor)}
        .brand:after{transform:scaleX(-1)}
        h1{font-size:3.46vh;letter-spacing:-.035em;line-height:1.25;white-space:nowrap;margin:0}
        h1:lang(zh),h1:lang(ko),h1:lang(ja){font-family:"Noto Sans CJK SC",sans-serif;letter-spacing:.01em}
        h1:lang(zh-Hant){font-family:"Noto Sans CJK TC",sans-serif}
        h1:lang(ja){font-family:"Noto Sans CJK JP",sans-serif}
        h1:lang(ko){font-family:"Noto Sans CJK KR",sans-serif}
        main{display:inline-block;background:#07050c;border:3px solid ${tint}a0;box-shadow:0 22px 115px #080411a6;
          border-radius:2.55vh;overflow:hidden;padding:0.36vh}
        img{display:block;height:81.7vh;border-radius:2.1vh}
        footer{margin-top:.8vh;color:${tint};font:italic 1.35vh "Noto Serif",serif;letter-spacing:.07em}
        </style><header><div class="brand">VELORA</div><h1></h1></header><main><img src="data:image/png;base64,${raw.toString('base64')}"></main><footer>${name}</footer>`)
      await p.locator('img').evaluate(img => img.decode())
      for(const [locale, titles] of Object.entries(captions)){
        const dir=path.join(output,locale)
        fs.mkdirSync(dir,{recursive:true})
        await p.evaluate(async ({locale,title})=>{
          document.documentElement.lang=locale
          const h=document.querySelector('h1')
          h.textContent=title
          h.style.fontSize=''
          await document.fonts.ready
          while(h.scrollWidth>innerWidth*.92 && parseFloat(getComputedStyle(h).fontSize)>42)
            h.style.fontSize=(parseFloat(getComputedStyle(h).fontSize)-2)+'px'
          if(h.scrollWidth>innerWidth*.93 || document.body.scrollHeight>innerHeight+1 ||
              document.querySelector('main').offsetWidth>innerWidth)
            throw Error('Layout overflows in '+locale)
        },{locale,title:titles[i]})
        await p.screenshot({path:path.join(dir,device+'-'+(i+1)+'-'+slug+'.jpg'),quality:95})
      }
    }
  } finally {await browser.close()}
}
render().catch(e=>{console.error(e.message);process.exitCode=1})
