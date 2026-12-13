import { randomBytes, scrypt, timingSafeEqual } from 'node:crypto';
import { promisify } from 'node:util';

const derive = promisify(scrypt);
export async function verifier(password, salt = randomBytes(16).toString('hex')) {
  const key = await derive(password, salt, 64, { N: 32768, maxmem: 64 * 1024 * 1024 });
  return salt + '.' + key.toString('hex');
}

export async function matches(password, expected) {
  if (typeof password !== 'string' || password.length > 128) return false;
  const actual = await verifier(password, expected.split('.')[0]);
  return timingSafeEqual(Buffer.from(actual), Buffer.from(expected));
}
