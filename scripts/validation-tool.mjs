import { accessSync, constants, realpathSync, statSync } from 'node:fs';
import { delimiter, dirname, isAbsolute, join, relative, sep } from 'node:path';

const checkout = realpathSync(join(import.meta.dirname, '..'));

function outsideCheckout(path) {
  const fromRoot = relative(checkout, path);
  return isAbsolute(fromRoot) || fromRoot === '..' || fromRoot.startsWith('..' + sep);
}

// Check both the link and its destination (Docker Desktop commonly installs a symlink).
// Windows uses ACLs instead of POSIX write bits.
function trusted(path) {
  if (!outsideCheckout(path)) return false;
  if (process.platform === 'win32') return true;
  for (let current = path; ; current = dirname(current)) {
    const { uid, mode } = statSync(current);
    if ((uid !== 0 && uid !== process.getuid()) || (mode & 0o002)) return false;
    if (current === dirname(current)) return true;
  }
}

export function validationTool(name, searchPath = process.env.PATH ?? '') {
  const binary = process.platform === 'win32' ? name + '.exe' : name;
  for (const directory of searchPath.split(delimiter)) {
    if (!isAbsolute(directory)) continue;
    const candidate = join(directory, binary);
    try {
      const path = realpathSync(candidate);
      if (!trusted(candidate) || !trusted(path) || !statSync(path).isFile()) continue;
      accessSync(path, constants.X_OK);
      // Swift's driver selects its command by the invoked name (swift vs swiftc).
      return candidate;
    } catch (error) {
      if (!['ENOENT', 'ENOTDIR', 'EACCES', 'ELOOP'].includes(error.code)) throw error;
    }
  }
  throw new Error(`Cannot find ${binary} in a trusted absolute PATH directory outside this checkout.`);
}
