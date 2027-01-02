#!/usr/bin/env python3
# 小秋 · 用 LIEF 将自有 ImGui dylib 注入 Terminus 壳，打包 IPA
import os, sys, shutil, plistlib, subprocess, zipfile, struct, hashlib

root, dylib, out = sys.argv[1], sys.argv[2], sys.argv[3]
work = os.path.join(root, "out", "ipa")
if os.path.exists(work):
    shutil.rmtree(work)
os.makedirs(work)

# 1. Terminus 壳 IPA
term_ipa = os.path.join(root, "terminus.ipa")
if not os.path.exists(term_ipa):
    subprocess.check_call([
        "curl", "-fL", "--retry", "3",
        "https://github.com/Revealer-team/Terminus/releases/download/main-latest/Terminus.ipa",
        "-o", term_ipa
    ])
with zipfile.ZipFile(term_ipa) as z:
    z.extractall(work)

app_old = os.path.join(work, "Payload", "Terminus.app")
app_new = os.path.join(work, "Payload", "小秋.app")
os.rename(app_old, app_new)
exe_old = os.path.join(app_new, "Terminus")
exe_new = os.path.join(app_new, "XiaoQiu")
os.rename(exe_old, exe_new)

# 2. Info.plist / 图标
plist = os.path.join(app_new, "Info.plist")
d = plistlib.load(open(plist, "rb"))
d["CFBundleDisplayName"] = "小秋"
d["CFBundleName"] = "小秋"
d["CFBundleExecutable"] = "XiaoQiu"
d["CFBundleIdentifier"] = "com.xiaoqiu.nativeesp"
plistlib.dump(d, open(plist, "wb"), fmt=plistlib.FMT_BINARY)

xq = os.path.join(root, "xiaoqiu")
for icon in ("AppIcon60x60@2x.png", "AppIcon76x76@2x~ipad.png"):
    src = os.path.join(xq, icon)
    if os.path.exists(src):
        shutil.copy2(src, os.path.join(app_new, icon))

fwdir = os.path.join(app_new, "Frameworks")
os.makedirs(fwdir, exist_ok=True)
shutil.copy2(dylib, os.path.join(fwdir, "libXiaoQiu.dylib"))

# 3. LIEF 注入 LC_LOAD_DYLIB
import lief
print("LIEF:", lief.__version__)
print("sign methods:", [m for m in dir(lief.MachO.Binary) if "sign" in m.lower()])
b = lief.MachO.parse(exe_new)
print("MachO objects:", len(list(b)))
for m in b:
    if m.header.file_type != lief.MachO.FileType.EXECUTE:
        continue
    m.add_library("@executable_path/Frameworks/libXiaoQiu.dylib", weak=True)
    try:
        m.sign()
        print("ad-hoc signed by LIEF")
    except Exception as e:
        print("LIEF sign skipped:", e)
    m.write(exe_new)
    print("injected:", [str(x.name) for x in m.libraries if "XiaoQiu" in str(x.name)])
os.chmod(exe_new, 0o755)

# 4. 重打包
if os.path.exists(out):
    os.remove(out)
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as z:
    for dp, _, files in os.walk(os.path.join(work, "Payload")):
        for f in files:
            fp = os.path.join(dp, f)
            z.write(fp, os.path.relpath(fp, work))
print("IPA:", out, round(os.path.getsize(out) / 1048576, 2), "MB")
