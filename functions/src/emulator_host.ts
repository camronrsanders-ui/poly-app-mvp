// Emulator-only photo delivery host resolution.
//
// Production profile-photo delivery uses V4 signed URLs and never touches
// this module. Inside the local Functions emulator there is no
// service-account signing key, so photo access instead mints a Firebase
// download-token URL pointing at the Storage emulator on port 9199. The
// client reports the host it uses to reach the emulator (`emulatorHost`):
// loopback from a simulator on the same machine, `10.0.2.2` from the
// Android emulator, or the dev machine's LAN address from a physical
// phone on the same network.
//
// Only hosts that can plausibly be the dev machine are reflected into the
// minted URL: loopback, the Android-emulator alias, and RFC1918 private
// LAN addresses (10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16). Anything else
// — public addresses, hostnames, malformed values — falls back to
// loopback, so a stray or hostile value cannot redirect photo delivery
// somewhere else.
const passthroughHosts = new Set(['127.0.0.1', 'localhost', '10.0.2.2']);

function isRfc1918Address(host: string): boolean {
  const match = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(host);
  if (!match) return false;
  const octets = match.slice(1).map(Number);
  if (octets.some((octet) => octet > 255)) return false;
  const [first, second] = octets;
  return (
    first === 10 ||
    (first === 172 && second >= 16 && second <= 31) ||
    (first === 192 && second === 168)
  );
}

export function resolveEmulatorPhotoHost(requestedHost: string): string {
  if (passthroughHosts.has(requestedHost) || isRfc1918Address(requestedHost)) {
    return requestedHost;
  }
  return '127.0.0.1';
}
