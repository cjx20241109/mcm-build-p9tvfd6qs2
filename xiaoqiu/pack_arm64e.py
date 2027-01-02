import os, sys, shutil, zipfile, plistlib
from PIL import Image, ImageDraw, ImageFont

root, exe, oss, out = sys.argv[1:5]
app = os.path.join(root, "payload_arm64e", "Payload", "小秋.app")
shutil.rmtree(os.path.join(root, "payload_arm64e"), ignore_errors=True)
os.makedirs(app, exist_ok=True)

info = {
    "CFBundleDisplayName": "小秋",
    "CFBundleName": "小秋",
    "CFBundleExecutable": "XiaoQiu",
    "CFBundleIdentifier": "com.xiaoqiu.nativeesp",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": "2.0",
    "CFBundleVersion": "2",
    "MinimumOSVersion": "27.0",
    "UIRequiredDeviceCapabilities": ["arm64e"],
    "UILaunchScreen": {},
    "UIApplicationSceneManifest": {
        "UIApplicationSupportsMultipleScenes": False,
        "UISceneConfigurations": {
            "UIWindowSceneSessionRoleApplication": [{
                "UISceneConfigurationName": "Default Configuration",
                "UISceneDelegateClassName": "XQSceneDelegate",
            }]
        },
    },
    "NSAppTransportSecurity": {"NSAllowsArbitraryLoads": True},
}
with open(os.path.join(app, "Info.plist"), "wb") as f:
    plistlib.dump(info, f, fmt=plistlib.FMT_BINARY)

shutil.copy2(exe, os.path.join(app, "XiaoQiu"))

hwx = os.path.join(oss, "memrw", "terminus", "resources")
if os.path.isdir(hwx):
    for fn in os.listdir(hwx):
        if fn.endswith(".hwx"):
            shutil.copy2(os.path.join(hwx, fn), os.path.join(app, fn))

FONT = r"C:/Windows/Fonts/msyhbd.ttc" if os.name == "nt" else "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
def make_icon(size, path):
    im = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    dr = ImageDraw.Draw(im)
    dr.rectangle((0, 0, size-1, size-1), fill=(18, 24, 34, 255))
    dr.rounded_rectangle((size//12, size//12, size-size//12, size-size//12), radius=size//6,
                         outline=(0, 214, 194, 255), width=max(2, size//24))
    dr.polygon([(size//8, size*3//4), (size-size//8, size*3//4),
                (size-size//8, size-size//8), (size//8, size-size//8)], fill=(220, 62, 74, 255))
    try:
        font = ImageFont.truetype(FONT, int(size*0.40))
        txt = "小秋"
        bb = dr.textbbox((0, 0), txt, font=font)
        tw, th = bb[2]-bb[0], bb[3]-bb[1]
        x, y = (size-tw)//2 - bb[0], (size-th)//2 - bb[1] - size//12
        dr.text((x, y), txt, font=font, fill=(255, 255, 255, 255))
    except Exception:
        pass
    im.save(path)
make_icon(120, os.path.join(app, "AppIcon60x60@2x.png"))
make_icon(152, os.path.join(app, "AppIcon76x76@2x~ipad.png"))

if os.path.exists(out): os.remove(out)
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as z:
    base = os.path.join(root, "payload_arm64e")
    for dp, _, fs in os.walk(base):
        for f in fs:
            fp = os.path.join(dp, f)
            z.write(fp, os.path.relpath(fp, base))
print("PACKED", out, os.path.getsize(out))
