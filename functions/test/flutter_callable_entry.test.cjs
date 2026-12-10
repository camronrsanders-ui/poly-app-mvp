const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {test} = require('node:test');

test('the compiled Functions package registers all Flutter callables', () => {
  const flutterLib = path.resolve(__dirname, '../../lib');
  const transportPath = path.join(flutterLib, 'services', 'callable_http.dart');
  const references = new Map();
  for (const file of fs.readdirSync(flutterLib, {recursive: true, withFileTypes: true})) {
    if (!file.isFile() || !file.name.endsWith('.dart')) continue;
    const absolute = path.join(file.parentPath, file.name);
    const source = fs.readFileSync(absolute, 'utf8');
    const isTransport = absolute === transportPath;
    // Keep endpoint names visible at the SDK call site, including when the
    // FirebaseFunctions instance is held behind an injected service alias.
    for (const match of source.matchAll(/\.\s*(httpsCallable(?:FromUri|FromUrl)?)\b/g)) {
      const line = source.slice(0, match.index).split('\n').length;
      const location = `lib/${path.relative(flutterLib, absolute)}:${line}`;
      const rest = source.slice(match.index + match[0].length);
      const argument = /^\s*\(\s*(['"])([A-Za-z][A-Za-z0-9_-]*)\1(?=\s*[,)])/
        .exec(rest);
      // The one designated transport seam (lib/services/callable_http.dart)
      // forwards its `name` parameter to the SDK; that single non-literal
      // call is the seam itself, not an unresolved call site.
      const forwarded = isTransport && /^\s*\(\s*name\s*\)/.test(rest);
      assert.ok(
        (match[1] === 'httpsCallable' && argument) || forwarded,
        `${location}: use httpsCallable with a literal Functions export name, or extend this guard to resolve the new call form`,
      );
      if (argument && !references.has(argument[2])) {
        references.set(argument[2], location);
      }
    }
    // The shared transport's call sites: every callFunction invocation
    // outside the transport file itself must name its Functions export
    // literally, so the export check below covers the whole client.
    if (!isTransport) {
      for (const match of source.matchAll(/\bcallFunction\s*\(/g)) {
        const line = source.slice(0, match.index).split('\n').length;
        const location = `lib/${path.relative(flutterLib, absolute)}:${line}`;
        const argument = /^\s*(['"])([A-Za-z][A-Za-z0-9_-]*)\1(?=\s*[,)])/
          .exec(source.slice(match.index + match[0].length));
        assert.ok(
          argument,
          `${location}: use callFunction with a literal Functions export name, or extend this guard to resolve the new call form`,
        );
        if (!references.has(argument[2])) references.set(argument[2], location);
      }
    }
  }

  // Prevent the scan from passing vacuously if the client or scanner changes.
  for (const name of [
    'getCheckIn',
    'setMyCheckInState',
    'clearMyCheckInState',
    'setSharedCheckInNote',
    'clearSharedCheckInNote',
  ]) {
    assert.ok(references.has(name), `Missing Flutter check-in call: ${name}`);
  }

  // Load package.json's actual compiled main entry point, as Firebase does.
  // No callable is invoked and no data is accessed.
  process.env.GCLOUD_PROJECT = 'demo-polycircle';
  process.env.FIREBASE_CONFIG = JSON.stringify({
    projectId: 'demo-polycircle',
    storageBucket: 'demo-polycircle.appspot.com',
  });
  const entry = require('..');
  for (const [name, location] of references) {
    assert.equal(typeof entry[name], 'function', `${location}: missing Functions export ${name}`);
    assert.ok(
      entry[name].__endpoint?.callableTrigger,
      `${location}: Functions export ${name} is not registered as a callable`,
    );
  }
});
