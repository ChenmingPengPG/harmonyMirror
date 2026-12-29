import { Want } from '@kit.AbilityKit'
import { util } from '@kit.ArkTS'
import { cert } from '@kit.DeviceCertificateKit'
import { socket } from '@kit.NetworkKit'

// A single HDC request. Never persist these fields or include them in logs.
export class Link {
  mode: string = ''
  port: number = 0
  cert: string = ''
  nonce: string = ''
  expires: number = 0
}

export function linkFromWant(want: Want): Link | undefined {
  const params = want.parameters
  // HDC launches aa locally as shell. A remote Want lacks a trusted caller UID.
  if (want.deviceId || !params || params['ohos.aafwk.param.callerUid'] !== 2000 ||
    params['ohos.ability.params.abilityRecoveryRestart'] === true) {
    return undefined
  }
  const mode = params['mode']
  const port = params['port']
  const certificate = params['cert']
  const nonce = params['nonce']
  if (typeof mode !== 'string' || (mode !== 'audio' && mode !== 'hevc') ||
    typeof port !== 'number' || !Number.isInteger(port) || port < 49152 || port > 65535 ||
    typeof certificate !== 'string' || certificate.length < 4 || certificate.length > 4096 ||
    certificate.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(certificate) ||
    typeof nonce !== 'string' || !/^[0-9a-f]{32}$/.test(nonce)) {
    return undefined
  }
  const link = new Link()
  link.mode = mode
  link.port = port
  link.cert = certificate
  link.nonce = nonce
  link.expires = Date.now() + 120000
  return link
}

export async function connectToMac(peer: socket.TLSSocket, link: Link, mode: string,
  stopped: () => boolean, disconnected: () => void): Promise<boolean> {
  const expires = link.expires
  if (link.mode !== mode || stopped() || !(expires > Date.now())) {
    return false
  }
  // Consume once even on failure. Reconnection requires a fresh Mac request.
  link.expires = 0
  let ca = '-----BEGIN CERTIFICATE-----\n'
  for (let i = 0; i < link.cert.length; i += 64) {
    ca += link.cert.slice(i, i + 64) + '\n'
  }
  ca += '-----END CERTIFICATE-----\n'
  try {
    await peer.bind({ address: '127.0.0.1', port: 0 })
    if (stopped() || expires <= Date.now()) {
      return false
    }
    peer.on('close', disconnected)
    peer.on('error', disconnected)
    await peer.connect({
      address: { address: '127.0.0.1', port: link.port },
      secureOptions: { ca, protocols: [socket.Protocol.TLSv12, socket.Protocol.TLSv13] },
      skipRemoteValidation: false,
      timeout: 5000
    })
    // Also pin the exact leaf before sending the one-time nonce or asking for capture.
    const remote = await peer.getRemoteCertificate()
    const der = remote.encodingFormat === cert.EncodingFormat.FORMAT_DER ?
      remote.data : (await (await cert.createX509Cert(remote)).getEncoded()).data
    if (stopped() || expires <= Date.now() || new util.Base64Helper().encodeToStringSync(der) !== link.cert) {
      return false
    }
    await peer.send(link.nonce)
    return !stopped() && expires > Date.now()
  } catch (e) {
    return false
  }
}
