#!/usr/bin/env python3
# 小秋 · 100% 自有源码 IPA 打包（不含任何第三方壳 IPA）
import os, sys, shutil, plistlib, zipfile

root, exe, out = sys.argv[1], sys.argv[2], sys.argv[3]
xq = os.path.join(root, "xiaoqiu")
work = os.path.join(root, "out", "app")
if os.path.exists(work):
    shutil.rmtree(work)
os.makedirs(work)

app = os.path.join(work, "Payload", "小秋.app")
os.makedirs(app)
shutil.copy2(exe, os.path.join(app, "XiaoQiu"))
os.chmod(os.path.join(app, "XiaoQiu"), 0o755)
shutil.copy2(os.path.join(xq, "Info.plist"), os.path.join(app, "Info.plist"))
for icon in ("AppIcon60x60@2x.png", "AppIcon76x76@2x~ipad.png"):
    src = os.path.join(xq, icon)
    if os.path.exists(src):
        shutil.copy2(src, os.path.join(app, icon))

# Terminus ANE 内核读写必需的 .hwx 模型模板（krw_init 会校验 SHA256）
res = os.path.join(root, "terminus", "resources")
if os.path.isdir(res):
    for f in sorted(os.listdir(res)):
        if f.endswith(".hwx"):
            shutil.copy2(os.path.join(res, f), os.path.join(app, f))
            print("template:", f)
else:
    print("WARNING: terminus/resources missing, krw_init will fail")

# ad-hoc 签名（LIEF 支持时）
try:
    import lief
    b = lief.MachO.parse(os.path.join(app, "XiaoQiu"))
    for m in b:
        if m.header.file_type == lief.MachO.FileType.EXECUTE:
            m.sign()
            m.write(os.path.join(app, "XiaoQiu"))
    print("ad-hoc signed by LIEF", lief.__version__)
except Exception as e:
    print("signature step skipped (installer will sign):", e)

if os.path.exists(out):
    os.remove(out)
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as z:
    for dp, _, files in os.walk(os.path.join(work, "Payload")):
        for f in files:
            fp = os.path.join(dp, f)
            z.write(fp, os.path.relpath(fp, work))
print("IPA:", out, round(os.path.getsize(out) / 1048576, 2), "MB")
