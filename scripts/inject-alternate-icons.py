#!/usr/bin/env python3
"""Chèn khai báo CFBundleAlternateIcons cho icon Swiftgram + NSFaceIDUsageDescription
vào Info.plist app chính trong IPA.
Icon SG nằm trong Assets.car nhưng Info.plist hậu xử lý chỉ khai báo icon Telegram gốc,
iOS sẽ từ chối setAlternateIconName. Khoá ứng dụng Business Suite dùng
LAContext (SGBusinessApp/PrivacyApp.swift): thiếu NSFaceIDUsageDescription thì
iOS không hiện Face ID (evaluatePolicy lỗi/không prompt) — staging không có
Info.plist overlay của app gốc nên đây là điểm chèn chắc chắn duy nhất, chạy
sau build và trước slim-ipa.py trong codemagic.yaml. Đã có sẵn khoá (Telegram
gốc có khoá Face ID) thì giữ nguyên giá trị gốc, chỉ bổ sung khi thiếu/rỗng."""
import plistlib, shutil, sys, zipfile, os
ICONS=['SGBlack','SGLegacy','SGInverted','SGWhite','SGNight','SGSky','SGTitanium','SGPro','SGDay','SGGold','SGDucky','SGNeon','SGNeonBlue','SGGlass','SGSparkling']
FACE_ID_KEY='NSFaceIDUsageDescription'
FACE_ID_TEXT='Swiftgram dùng Face ID để mở khoá Business Suite và bảo vệ dữ liệu kinh doanh của bạn.'
path=sys.argv[1] if len(sys.argv)>1 else 'build/artifacts/Swiftgram.ipa'
tmp=path+'.tmp'
zin=zipfile.ZipFile(path); names=zin.namelist()
cands=[n for n in names if n.startswith('Payload/') and n.endswith('.app/Info.plist') and '/Watch/' not in n and '/PlugIns/' not in n]
cands.sort(key=lambda n:(n.count('/'),len(n)))
if not cands: sys.exit('LỖI: không thấy Info.plist app chính')
info=cands[0]; plist=plistlib.loads(zin.read(info))
for key in ('CFBundleIcons','CFBundleIcons~iphone'):
    icons=plist.get(key)
    if not isinstance(icons, dict):
        icons={}
        plist[key]=icons
    alt=icons.get('CFBundleAlternateIcons')
    if not isinstance(alt, dict):
        alt={}
        icons['CFBundleAlternateIcons']=alt
    for name in ICONS:
        # Entry có sẵn nhưng thiếu khoá (vd chỉ CFBundleIconName) phải bổ
        # sung từng khoá: setdefault cả entry sẽ giữ entry hỏng, verify
        # chỉ thấy tên tồn tại mà iOS vẫn từ chối đổi biểu tượng.
        entry=alt.get(name)
        if not isinstance(entry, dict):
            entry={}
            alt[name]=entry
        entry.setdefault('CFBundleIconName',name)
        if not entry.get('CFBundleIconFiles'):
            entry['CFBundleIconFiles']=[name]
        entry.setdefault('UIPrerenderedIcon',False)
face_id_before=plist.get(FACE_ID_KEY)
if not isinstance(face_id_before,str) or not face_id_before.strip():
    plist[FACE_ID_KEY]=FACE_ID_TEXT
new=plistlib.dumps(plist,fmt=plistlib.FMT_BINARY)
with zipfile.ZipFile(tmp,'w',zipfile.ZIP_DEFLATED,compresslevel=9) as zout:
    for i in zin.infolist():
        zout.writestr(i,new if i.filename==info else zin.read(i.filename))
zin.close(); shutil.move(tmp,path)
# Verify read-back cả hai khoá: iOS đọc CFBundleIcons~iphone trên iPhone,
# chỉ verify CFBundleIcons thì khoá ~iphone hỏng vẫn lặng lẽ qua.
z=zipfile.ZipFile(path); p=plistlib.loads(z.read(info))
for key in ('CFBundleIcons','CFBundleIcons~iphone'):
    alt=p.get(key,{}).get('CFBundleAlternateIcons',{})
    missing=[n for n in ICONS if n not in alt
             or not isinstance(alt.get(n),dict)
             or not alt[n].get('CFBundleIconName')
             or not alt[n].get('CFBundleIconFiles')]
    print(f'Alternate icons sau chèn ({key}):',sorted(alt.keys()))
    if missing: sys.exit(f'LỖI: {key} còn thiếu khai báo {missing}')
face_id_after=p.get(FACE_ID_KEY)
print(FACE_ID_KEY+':',repr(face_id_after),'(giữ nguyên của app gốc)' if face_id_before==face_id_after and face_id_before else '(đã bổ sung vì Info.plist gốc thiếu/rỗng)')
if not isinstance(face_id_after,str) or not face_id_after.strip():
    sys.exit(f'LỖI: {FACE_ID_KEY} vẫn thiếu/rỗng sau chèn — Face ID khoá Business Suite sẽ không hiện trên iPhone')
print('Chèn khai báo biểu tượng + Face ID OK')
