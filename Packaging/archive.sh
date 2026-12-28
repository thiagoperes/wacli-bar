#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${APPLE_TEAM_ID:?Set APPLE_TEAM_ID to your Apple Developer team ID}"
: "${DEVELOPMENT_IDENTITY:?Set DEVELOPMENT_IDENTITY to the full name of your Apple Development certificate}"
release=$(mktemp -d "$PWD/build/distribution-XXXXXX")
echo "$release"
cd "$release"
archive="$PWD/Wacli Bar.xcarchive"
app="$archive/Products/Applications/Wacli Bar.app"
id="$DEVELOPMENT_IDENTITY"
mkdir -p "$archive/Products/Applications"
ditto --noextattr --norsrc --noqtn '../Wacli Bar.app' "$app"
python3 - <<'PY'
import os,plistlib,datetime,subprocess,pathlib
root=pathlib.Path("Wacli Bar.xcarchive")
def cmd(*args):return subprocess.check_output(args,text=True).strip()
def save(file,content):
    with open(file,'wb') as f:plistlib.dump(content,f)
info=root/"Products/Applications/Wacli Bar.app/Contents/Info.plist"
data=plistlib.loads(info.read_bytes())
team=os.environ['APPLE_TEAM_ID']
sdk=cmd("xcrun","--sdk","macosx","--show-sdk-version")
build=cmd("xcrun","--sdk","macosx","--show-sdk-build-version")
meta=dict(CFBundleSupportedPlatforms=["MacOSX"],DTPlatformName="macosx",DTPlatformVersion=sdk,DTSDKName='macosx'+sdk,DTSDKBuild=build,DTPlatformBuild=build,DTXcodeBuild=cmd("xcodebuild","-version").split()[-1],BuildMachineOSBuild=cmd('sw_vers','-buildVersion'),LSApplicationCategoryType="public.app-category.utilities")
data.update(meta)
save(info,data)
props=dict(ApplicationPath='Applications/Wacli Bar.app',Architectures=['arm64','x86_64'],SigningIdentity=os.environ["DEVELOPMENT_IDENTITY"],Team=team,ProvisioningStyle="Manual")
for key in ["CFBundleIdentifier","CFBundleShortVersionString","CFBundleVersion"]:props[key]=data[key]
save(root/'Info.plist',dict(ArchiveVersion=2,CreationDate=datetime.datetime.utcnow(),Name='Wacli Bar',SchemeName='Wacli Bar',ApplicationProperties=props))
for dest in ['export','upload']:
    save(dest+'.plist',dict(method="developer-id",destination=dest,signingStyle='automatic',teamID=team,stripSwiftSymbols=True,manageAppVersionAndBuildNumber=False))
PY
codesign --force --options runtime --sign "$id" --identifier local.waclibar.confirm "$app/Contents/Helpers/ConfirmSend"
codesign --force --options runtime --sign "$id" --identifier local.waclibar.mcp "$app/Contents/Helpers/wacli-mcp"
codesign --force --options runtime --sign "$id" "$app"
codesign --verify --deep --strict --all-architectures --verbose=1 "$app"
