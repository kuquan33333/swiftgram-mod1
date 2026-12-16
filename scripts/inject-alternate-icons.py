#!/usr/bin/env python3
"""Chèn khai báo CFBundleAlternateIcons cho icon Swiftgram vào Info.plist trong IPA.
Icon SG nằm trong Assets.car nhưng Info.plist hậu xử lý chỉ khai báo icon Telegram gốc,
iOS sẽ từ chối setAlternateIconName. Chạy trước slim-ipa.py."""
import plistlib, shutil, sys, zipfile, os
ICONS=['SGBlack','SGLegacy','SGInverted','SGWhite','SGNight','SGSky','SGTitanium','SGPro','SGDay','SGGold','SGDucky','SGNeon','SGNeonBlue','SGGlass','SGSparkling']
path=sys.argv[1] if len(sys.argv)>1 else 'build/artifacts/Swiftgram.ipa'
tmp=path+'.tmp'
zin=zipfile.ZipFile(path); names=zin.namelist()
cands=[n for n in names if n.startswith('Payload/') and n.endswith('.app/Info.plist') and '/Watch/' not in n and '/PlugIns/' not in n]
cands.sort(key=lambda n:(n.count('/'),len(n)))
if not cands: sys.exit('LỖI: không thấy Info.plist app chính')
info=cands[0]; plist=plistlib.loads(zin.read(info))
for key in ('CFBundleIcons','CFBundleIcons~iphone'):
    icons=plist.setdefault(key,{})
    alt=icons.setdefault('CFBundleAlternateIcons',{})
    for name in ICONS:
        alt.setdefault(name,{'CFBundleIconName':name,'CFBundleIconFiles':[name],'UIPrerenderedIcon':False})
new=plistlib.dumps(plist,fmt=plistlib.FMT_BINARY)
with zipfile.ZipFile(tmp,'w',zipfile.ZIP_DEFLATED,compresslevel=9) as zout:
    for i in zin.infolist():
        zout.writestr(i,new if i.filename==info else zin.read(i.filename))
zin.close(); shutil.move(tmp,path)
# Verify read-back
z=zipfile.ZipFile(path); p=plistlib.loads(z.read(info))
alt=p.get('CFBundleIcons',{}).get('CFBundleAlternateIcons',{})
missing=[n for n in ICONS if n not in alt]
print('Alternate icons sau chèn:',sorted(alt.keys()))
if missing: sys.exit(f'LỖI: còn thiếu khai báo {missing}')
print('Chèn khai báo biểu tượng OK')
