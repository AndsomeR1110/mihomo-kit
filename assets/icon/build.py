# 重新生成图标：python3 assets/icon/build.py（需要 rsvg-convert 和 Pillow）。改形状就改下面的坐标；
# 托盘（KitArt.Logo）、macOS 菜单栏（Icons）里有同一组坐标的矢量版，要一起改
import io,json,os,struct,subprocess
from PIL import Image
R=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..','')
B=json.load(open(R+'assets/palette.json',encoding='utf-8'))['brand']   # 颜色在这里改
C='<!-- mihomo-kit 图标「线路图」：一条线路画出 m，中间分流，右边走到终点站（出口）。原创设计，可自由用于本项目 -->'
def big(on):
    g=(B['top'],B['bottom']) if on else ('#868B95','#5F646E')
    ink=B['ink'] if on else '#FFFFFF'
    if on:
        end='<path d="M 398 226 V 366"/>'; dot='<circle cx="398" cy="372" r="52" fill="%s"/>'%B['terminus']
    else:
        end='<path d="M 398 226 V 262"/>'; dot='<circle cx="398" cy="372" r="37" fill="none" stroke="#FFFFFF" stroke-width="30"/>'
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="512" height="512">
  {C}
  <defs>
    <linearGradient id="bg" x1="0" y1="24" x2="0" y2="488" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="{g[0]}"/>
      <stop offset="1" stop-color="{g[1]}"/>
    </linearGradient>
  </defs>
  <rect x="24" y="24" width="464" height="464" rx="112" fill="url(#bg)"/>
  <g fill="none" stroke="{ink}" stroke-width="54" stroke-linecap="round" stroke-linejoin="round">
    <path d="M 114 372 V 226 A 71 71 0 0 1 256 226 V 372"/>
    <path d="M 256 226 A 71 71 0 0 1 398 226"/>
    {end}
  </g>
  {dot}
</svg>
'''
def small(on):
    g=B['base'] if on else '#6F747E'
    ink=B['ink'] if on else '#FFFFFF'
    if on: end='<path d="M 408 214 V 380"/>'; dot='<circle cx="408" cy="380" r="70" fill="%s"/>'%B['terminus']
    else: end=''; dot='<circle cx="408" cy="384" r="42" fill="none" stroke="#FFFFFF" stroke-width="44"/>'
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="512" height="512">
  {C}
  <!-- 16–32 像素用：满幅、线更粗、平涂 -->
  <rect width="512" height="512" rx="104" fill="{g}"/>
  <g fill="none" stroke="{ink}" stroke-width="72" stroke-linecap="round" stroke-linejoin="round">
    <path d="M 104 400 V 214 A 76 76 0 0 1 256 214 V 400"/>
    <path d="M 256 214 A 76 76 0 0 1 408 214"/>
    {end}
  </g>
  {dot}
</svg>
'''
def png(svg,n):
    return subprocess.run(['rsvg-convert','-w',str(n),'-h',str(n)],input=svg.encode(),capture_output=True,check=True).stdout
def ico(on,path):
    ims=[(n,png(small(on) if n<=32 else big(on),n)) for n in (16,20,24,28,32,40,48,64,128,256)]
    out=struct.pack('<HHH',0,1,len(ims)); off=6+16*len(ims); body=b''
    for n,p in ims:
        # 小尺寸用 32 位 BMP（老的 GDI+ / LoadImage 都认），256 用 PNG
        if n<256:
            im=Image.open(io.BytesIO(p)).convert('RGBA'); px=im.transpose(Image.FLIP_TOP_BOTTOM).tobytes('raw','BGRA')
            mask=b'\0'*((n+31)//32*4*n); d=struct.pack('<IiiHHIIiiII',40,n,n*2,1,32,0,len(px)+len(mask),0,0,0,0)+px+mask
        else: d=p
        out+=struct.pack('<BBBBHHII',n%256,n%256,0,0,1,32,len(d),off+len(body)); body+=d
    open(path,'wb').write(out+body)
for on,nm in ((1,'app'),(0,'off')):
    open(R+f'assets/icon/{nm}.svg','w').write(big(on)); open(R+f'assets/icon/{nm}-small.svg','w').write(small(on))
open(R+'panel-icon.svg','w').write(big(1))
ico(1,R+'panel-icon.ico'); ico(0,R+'panel-icon-off.ico')
