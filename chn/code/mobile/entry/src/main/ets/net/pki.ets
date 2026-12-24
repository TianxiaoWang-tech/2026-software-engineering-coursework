/**
 * mobile/entry/src/main/ets/net/pki.ets
 * 内置演示 CA 的处理：把 rawfile 里的 ca.pem 复制到应用沙箱，
 * 供 webSocket 的 caPath 使用（@ohos.net.webSocket 要求沙箱内的 PEM 文件路径）。
 */

import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';

const CA_NAME = 'ca.pem';

/**
 * 将 rawfile 中的 ca.pem 写到 filesDir，返回可传给 WebSocketRequestOptions.caPath 的路径。
 * 失败时返回空串（调用方回退为系统预置 CA）。
 */
export function ensureBundledCa(context: common.UIAbilityContext): string {
  const dest = `${context.filesDir}/${CA_NAME}`;
  try {
    const raw: Uint8Array = context.resourceManager.getRawFileContentSync(CA_NAME);
    const file = fs.openSync(dest, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, raw.buffer);
    fs.closeSync(file);
    console.info('[GW] 已写入演示 CA: ' + dest);
    return dest;
  } catch (e) {
    console.warn('[GW] 读取内置 CA 失败: ' + (e as Error).message);
    return '';
  }
}
