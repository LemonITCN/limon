import * as fs from 'fs';
import path from 'path';
import { appTasks } from '@ohos/hvigor-ohos-plugin';
import { flutterHvigorPlugin } from 'flutter-hvigor-plugin';

// 签名：华为 AppGallery Connect 给 cn.lemonit.limon 颁发的证书（含本机路径与加密口令，不入库）。
// 放本目录 signing.local.json，或环境变量 LIMON_OHOS_SIGNING 指向的同格式文件。
// 格式：{ "type": "HarmonyOS", "material": { certpath, keyAlias, keyPassword, profile, signAlg, storeFile, storePassword } }，
// material 即 DevEco Studio 在 Project Structure > Signing Configs 里填好证书后写进 build-profile.json5 的那一段。
// 没有签名文件时出未签名的 HAP（只能检查编译，不能装机）。
function localSigning(): object | undefined {
  const file = process.env.LIMON_OHOS_SIGNING ?? path.join(__dirname, 'signing.local.json');
  if (!fs.existsSync(file)) {
    return undefined;
  }
  const cfg = JSON.parse(fs.readFileSync(file, 'utf-8'));
  return { name: 'default', type: cfg.type ?? 'HarmonyOS', material: cfg.material };
}

const signing = localSigning();

export default {
  system: appTasks,
  plugins: [flutterHvigorPlugin(path.dirname(__dirname))],
  config: signing ? { ohos: { overrides: { signingConfig: signing } } } : {}
}
