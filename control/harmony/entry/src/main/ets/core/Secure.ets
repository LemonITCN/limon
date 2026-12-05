import { huks } from '@kit.UniversalKeystoreKit';
import { userAuth } from '@kit.UserAuthenticationKit';
import { util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';

// 安全存储与生物识别密钥（docs/security.md 1、2.3）：
// - 令牌：HUKS 里一把不可导出的 AES-256-GCM 密钥加密后放 Preferences；
// - 生物识别解锁：HUKS 里一把 ECC P-256 签名密钥，访问控制绑定用户认证（指纹 / 人脸），
//   每次签名前先用 UserAuthKit 拿到认证令牌，HUKS 校验通过才签。

const TOKEN_KEY_ALIAS: string = 'limon_token_aes';
const AAD: string = 'limon-token-v1';

function utf8(s: string): Uint8Array {
  return new util.TextEncoder().encodeInto(s);
}

function fromUtf8(b: Uint8Array): string {
  return util.TextDecoder.create('utf-8').decodeToString(b);
}

export function b64(b: Uint8Array): string {
  return new util.Base64Helper().encodeToStringSync(b);
}

export function fromB64(s: string): Uint8Array {
  return new util.Base64Helper().decodeSync(s);
}

function randomBytes(n: number): Uint8Array {
  const r = cryptoFramework.createRandom();
  return r.generateRandomSync(n).data;
}

function aesProps(purpose: huks.HuksKeyPurpose): huks.HuksParam[] {
  const p: huks.HuksParam[] = [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
    { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
    { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: purpose },
    { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
    { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM }
  ];
  return p;
}

async function ensureTokenKey(): Promise<void> {
  const exists = await huks.hasKeyItem(TOKEN_KEY_ALIAS, { properties: [] });
  if (exists) {
    return;
  }
  const opts: huks.HuksOptions = {
    properties: aesProps(huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT)
  };
  await huks.generateKeyItem(TOKEN_KEY_ALIAS, opts);
}

/** 加密：返回 base64(nonce 12 字节 + 密文 + 标签 16 字节)。 */
export async function sealString(plain: string): Promise<string> {
  await ensureTokenKey();
  const nonce = randomBytes(12);
  const props = aesProps(huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT);
  props.push({ tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA, value: utf8(AAD) });
  props.push({ tag: huks.HuksTag.HUKS_TAG_NONCE, value: nonce });
  const opts: huks.HuksOptions = { properties: props };
  const h = await huks.initSession(TOKEN_KEY_ALIAS, opts);
  opts.inData = utf8(plain);
  const r = await huks.finishSession(h.handle, opts);
  const out = r.outData ?? new Uint8Array(0);
  const all = new Uint8Array(nonce.length + out.length);
  all.set(nonce, 0);
  all.set(out, nonce.length);
  return b64(all);
}

export async function openString(sealed: string): Promise<string> {
  const all = fromB64(sealed);
  if (all.length < 12 + 16) {
    throw new Error('密文太短');
  }
  const nonce = all.slice(0, 12);
  const cipher = all.slice(12, all.length - 16);
  const tag = all.slice(all.length - 16);
  const props = aesProps(huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT);
  props.push({ tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA, value: utf8(AAD) });
  props.push({ tag: huks.HuksTag.HUKS_TAG_NONCE, value: nonce });
  props.push({ tag: huks.HuksTag.HUKS_TAG_AE_TAG, value: tag });
  const opts: huks.HuksOptions = { properties: props };
  const h = await huks.initSession(TOKEN_KEY_ALIAS, opts);
  opts.inData = cipher;
  const r = await huks.finishSession(h.handle, opts);
  return fromUtf8(r.outData ?? new Uint8Array(0));
}

// ---------------- 生物识别 ----------------

/** 设备能不能用强生物识别（指纹或人脸，ATL3）。 */
export function biometricAvailable(): boolean {
  return authTypeAvailable(userAuth.UserAuthType.FINGERPRINT) || authTypeAvailable(userAuth.UserAuthType.FACE);
}

function authTypeAvailable(t: userAuth.UserAuthType): boolean {
  try {
    userAuth.getAvailableStatus(t, userAuth.AuthTrustLevel.ATL3);
    return true;
  } catch (e) {
    return false;
  }
}

function availableBioTypes(): userAuth.UserAuthType[] {
  const list: userAuth.UserAuthType[] = [];
  if (authTypeAvailable(userAuth.UserAuthType.FACE)) {
    list.push(userAuth.UserAuthType.FACE);
  }
  if (authTypeAvailable(userAuth.UserAuthType.FINGERPRINT)) {
    list.push(userAuth.UserAuthType.FINGERPRINT);
  }
  return list;
}

function signProps(): huks.HuksParam[] {
  const p: huks.HuksParam[] = [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_ECC },
    { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_ECC_KEY_SIZE_256 },
    { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN },
    { tag: huks.HuksTag.HUKS_TAG_DIGEST, value: huks.HuksKeyDigest.HUKS_DIGEST_SHA256 }
  ];
  return p;
}

/**
 * 生成生物识别解锁密钥（已有同名的先删掉），返回公钥（HUKS 导出的 X.509 SubjectPublicKeyInfo DER）base64。
 * 访问控制：指纹或人脸认证通过才能用；新录入生物特征后密钥作废。
 */
export async function createBiometricKey(alias: string): Promise<string> {
  await deleteBiometricKey(alias);
  const props: huks.HuksParam[] = [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_ECC },
    { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_ECC_KEY_SIZE_256 },
    { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_VERIFY },
    { tag: huks.HuksTag.HUKS_TAG_DIGEST, value: huks.HuksKeyDigest.HUKS_DIGEST_SHA256 },
    {
      tag: huks.HuksTag.HUKS_TAG_USER_AUTH_TYPE,
      value: huks.HuksUserAuthType.HUKS_USER_AUTH_TYPE_FINGERPRINT | huks.HuksUserAuthType.HUKS_USER_AUTH_TYPE_FACE
    },
    { tag: huks.HuksTag.HUKS_TAG_KEY_AUTH_ACCESS_TYPE, value: huks.HuksAuthAccessType.HUKS_AUTH_ACCESS_INVALID_NEW_BIO_ENROLL },
    { tag: huks.HuksTag.HUKS_TAG_CHALLENGE_TYPE, value: huks.HuksChallengeType.HUKS_CHALLENGE_TYPE_NORMAL }
  ];
  await huks.generateKeyItem(alias, { properties: props });
  const r = await huks.exportKeyItem(alias, { properties: [] });
  return b64(r.outData ?? new Uint8Array(0));
}

export async function deleteBiometricKey(alias: string): Promise<void> {
  try {
    const exists = await huks.hasKeyItem(alias, { properties: [] });
    if (exists) {
      await huks.deleteKeyItem(alias, { properties: [] });
    }
  } catch (e) {
    // 不存在：忽略
  }
}

export async function hasBiometricKey(alias: string): Promise<boolean> {
  try {
    return await huks.hasKeyItem(alias, { properties: [] });
  } catch (e) {
    return false;
  }
}

/** 系统生物识别弹窗：用 HUKS 给的挑战做认证，成功返回认证令牌。 */
function authWithChallenge(challenge: Uint8Array, title: string): Promise<Uint8Array> {
  return new Promise<Uint8Array>((resolve, reject) => {
    try {
      const param: userAuth.AuthParam = {
        challenge: challenge,
        authType: availableBioTypes(),
        authTrustLevel: userAuth.AuthTrustLevel.ATL3
      };
      const widget: userAuth.WidgetParam = { title: title };
      const inst = userAuth.getUserAuthInstance(param, widget);
      inst.on('result', {
        onResult: (r: userAuth.UserAuthResult) => {
          if (r.result === userAuth.UserAuthResultCode.SUCCESS && r.token !== undefined) {
            resolve(r.token);
          } else if (r.result === userAuth.UserAuthResultCode.CANCELED) {
            reject(new Error('已取消'));
          } else {
            reject(new Error('生物识别未通过'));
          }
        }
      });
      inst.start();
    } catch (e) {
      reject(new Error('无法使用生物识别'));
    }
  });
}

/** 生物识别后用密钥签名，返回 DER 编码的 ECDSA 签名 base64。 */
export async function biometricSign(alias: string, data: Uint8Array, title: string): Promise<string> {
  const opts: huks.HuksOptions = { properties: signProps() };
  const session = await huks.initSession(alias, opts);
  const challenge = session.challenge ?? new Uint8Array(32);
  let authToken: Uint8Array;
  try {
    authToken = await authWithChallenge(challenge, title);
  } catch (e) {
    try {
      await huks.abortSession(session.handle, opts);
    } catch (_) {
      // 忽略
    }
    throw e as Error;
  }
  const finish: huks.HuksOptions = { properties: signProps(), inData: data };
  const r = await huks.finishSession(session.handle, finish, authToken);
  return b64(r.outData ?? new Uint8Array(0));
}
