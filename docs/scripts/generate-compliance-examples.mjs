// Writes docs/guide/compliance-examples.md, the page that lists the example rulebook and code rules in
// examples/compliance/ (every rule, signal, capability and list), so the docs never drift from the files.
// Runs before every docs build (package.json) and can be run on its own:
//
//   node docs/scripts/generate-compliance-examples.mjs
//
// Uses only Node.js built-in modules.

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseYAML } from './yaml-lite.mjs';
import { versionPlaceholder } from './version.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '../..');
const examplesDir = path.join(repoRoot, 'examples/compliance');
const rulebookDir = path.join(examplesDir, 'rulebook');
const codeRulesDir = path.join(examplesDir, 'code-rules');
const outFile = path.resolve(__dirname, '../guide/compliance-examples.md');
const REPO = 'https://github.com/appibara-ltd/appitool';
const fileLink = (relative) => `${REPO}/blob/main/${relative}`;

const read = (file) => parseYAML(fs.readFileSync(file, 'utf8'), path.relative(repoRoot, file));
const readOptional = (name) => {
  const file = path.join(codeRulesDir, name);
  return fs.existsSync(file) ? read(file) : null;
};

// Table cells: no pipes, no line breaks, nothing VitePress would read as HTML or Vue.
const cell = (value) =>
  String(value ?? '')
    .replace(/\s+/g, ' ')
    .replace(/\|/g, '\\|')
    .replace(/</g, '&lt;')
    .replace(/\{\{/g, '&#123;&#123;')
    .trim();
const code = (value) => '`' + String(value).replace(/\|/g, '\\|') + '`';
const list = (values) => (values ?? []).map(code).join(', ');

function rules() {
  const files = fs.readdirSync(rulebookDir).filter((f) => /\.(ya?ml|json)$/.test(f) && f !== 'version.json').sort();
  return files.map((file) => {
    const rule = file.endsWith('.json') ? JSON.parse(fs.readFileSync(path.join(rulebookDir, file), 'utf8')) : read(path.join(rulebookDir, file));
    for (const key of ['id', 'guideline', 'title', 'severity', 'checks']) {
      if (rule[key] == null) throw new Error(`examples/compliance/rulebook/${file}: ${key} is missing`);
    }
    return { ...rule, file };
  });
}

/// `precheck (custom-review-prompt, rating-sentiment-filter), code`: each kind of check once, with the
/// appitool rule ids it names.
function answeredBy(checks) {
  const kinds = new Map();
  for (const check of checks) {
    const refs = kinds.get(check.by) ?? [];
    if (check.ref) refs.push(check.ref);
    kinds.set(check.by, refs);
  }
  return [...kinds].map(([by, refs]) => (refs.length ? `${code(by)} (${list(refs)})` : code(by))).join(', ');
}

function rulebookSection() {
  const all = rules();
  const version = JSON.parse(fs.readFileSync(path.join(rulebookDir, 'version.json'), 'utf8'));
  const lines = [
    '## Rulebook',
    '',
    `[\`examples/compliance/rulebook\`](${REPO}/tree/main/examples/compliance/rulebook) holds ${all.length} rules, version ${version.version} (\`${version.snapshotId}\`). The format is described under [Rulebook](/commands/compliance#rulebook). **Answered by** names the kinds of check a rule takes findings from (\`precheck\` source checks, \`ipa\` built-app checks, \`asc\` store listing review, \`claude\` semantic review, \`sim\` runtime checks, \`code\` code checker), with the appitool rule ids a rule names by \`ref\`; a rule without a \`ref\` answers to findings of its own id. The \`history\` entries use placeholder app and account names.`,
    '',
    '| Rule | Guideline | Severity | Risk | Answered by | Title |',
    '|:---|:---|:---|:---|:---|:---|',
  ];
  for (const rule of all) {
    const extras = rule.terms ? ` (word list: ${rule.terms.length} terms)` : '';
    const title = cell(rule.title) + extras;
    lines.push(
      `| [${code(rule.id)}](${fileLink(`examples/compliance/rulebook/${rule.file}`)}) | ${cell(rule.guideline)} | ${cell(rule.severity)} | ${cell(rule.risk ?? '')} | ${answeredBy(rule.checks)} | ${title} |`
    );
  }
  return lines;
}

const families = [
  ['rm-', 'Review mode', 'code that shows App Review a different app than users get'],
  ['hc-', 'Hidden code', 'code that is downloaded, switched on remotely or kept out of review'],
  ['pw-', 'Paywall tricks', 'purchase flows App Review rejects'],
  ['call-', 'Capability calls', "the call idioms that show the app uses a capability (`call-<capability>-<what>`)"],
];

function signalsSection() {
  const { signals } = read(path.join(codeRulesDir, 'signals.yaml'));
  const lines = [
    '### Signals',
    '',
    `[\`signals.yaml\`](${fileLink('examples/compliance/code-rules/signals.yaml')}) holds ${signals.length} signals, each a JavaScript regular expression over source text with comments stripped. The checks read a signal by its id. **Strength**: \`strong\` is worth a finding by itself, \`medium\` needs a second condition or a person's look, \`weak\` only changes another signal's weight.`,
  ];
  for (const [prefix, title, about] of families) {
    const group = signals.filter((s) => s.id.startsWith(prefix));
    if (!group.length) continue;
    lines.push('', `#### ${title} (\`${prefix}\`)`, '', `${group.length} signals: ${about}.`, '', '| Signal | Strength | Languages | Looks for |', '|:---|:---|:---|:---|');
    for (const signal of group) {
      lines.push(`| ${code(signal.id)} | ${cell(signal.strength)} | ${cell((signal.langs ?? []).join(', '))} | ${cell(signal.note)} |`);
    }
  }
  const other = signals.filter((s) => !families.some(([prefix]) => s.id.startsWith(prefix)));
  if (other.length) throw new Error(`signals.yaml: ids without a known prefix: ${other.map((s) => s.id).join(', ')}`);
  return lines;
}

function capabilitiesSection() {
  const { capabilities, expoPluginOptions = {}, backgroundModes = {} } = read(path.join(codeRulesDir, 'capabilities.yaml'));
  const count = (values) => (values ?? []).length;
  const lines = [
    '### Capabilities',
    '',
    `[\`capabilities.yaml\`](${fileLink('examples/compliance/code-rules/capabilities.yaml')}) says which packages (npm, pub), pods and Info.plist keys mean which capability. The counts are the names listed; the file has the names.`,
    '',
    '| Capability | npm | pub | pods | Info.plist keys |',
    '|:---|---:|---:|---:|:---|',
  ];
  for (const [name, def] of Object.entries(capabilities)) {
    lines.push(`| ${code(name)} | ${count(def.npm)} | ${count(def.pub)} | ${count(def.pods)} | ${list(def.plistKeys)} |`);
  }
  lines.push(
    '',
    `**Expo config plugins** (${Object.keys(expoPluginOptions).length}): which plugin option writes which Info.plist key, so a permission text in \`app.json\` or \`app.config.*\` counts as if it were in the plist: ${list(Object.keys(expoPluginOptions))}.`,
    '',
    '**Background modes**: the packages and pods that run in each `UIBackgroundModes` value, and the signals that show the app\'s own code doing so. A declared mode none of them (nor native code calling the mode\'s API) accounts for gets a warning; modes not listed are judged by the native API search alone.',
    '',
    '| Mode | npm | pub | pods | Signals |',
    '|:---|---:|---:|---:|:---|',
  );
  for (const [mode, def] of Object.entries(backgroundModes)) {
    lines.push(`| ${code(mode)} | ${count(def.npm)} | ${count(def.pub)} | ${count(def.pods)} | ${list(def.signals)} |`);
  }
  return lines;
}

function optionalSection() {
  const lines = [];
  const privacy = readOptional('privacy-manifest.yaml');
  if (privacy) {
    const core = Object.entries(privacy.packages).filter(([, p]) => p.tier === 'core').map(([name]) => name);
    const library = Object.keys(privacy.packages).filter((name) => !core.includes(name));
    lines.push(
      '### Privacy manifest',
      '',
      `[\`privacy-manifest.yaml\`](${fileLink('examples/compliance/code-rules/privacy-manifest.yaml')}) lists ${Object.keys(privacy.categories).length} Required Reason API categories with the reasons an app may give (and those only a third-party SDK may), and ${Object.keys(privacy.packages).length} packages with the categories their iOS code uses. See [Expo and React Native privacy manifest](/commands/compliance#expo-and-react-native-privacy-manifest).`,
      '',
      '| Category | App reasons | SDK-only reasons |',
      '|:---|:---|:---|',
      ...Object.entries(privacy.categories).map(([name, c]) => `| ${code(name)} | ${list(c.app)} | ${list(c.sdkOnly)} |`),
      '',
      `Core packages (React Native and Expo): ${list(core)}.`,
      '',
      `Other packages: ${list(library)}.`,
      ''
    );
  }
  const sdks = readOptional('commonly-used-sdks.yaml');
  if (sdks) {
    lines.push(
      '### Commonly used SDKs',
      '',
      `[\`commonly-used-sdks.yaml\`](${fileLink('examples/compliance/code-rules/commonly-used-sdks.yaml')}) is Apple's [list of commonly used third-party SDKs](${sdks.source}), ${sdks.sdks.length} names with pod and package aliases, each of which must ship a privacy manifest and, as a binary, a signature (ITMS-91061): ${list(sdks.sdks)}.`,
      ''
    );
  }
  const fonts = readOptional('apple-fonts.yaml');
  if (fonts) {
    const shown = ['iOS', 'macOS', 'tvOS', 'watchOS'];
    const rows = shown.map((platform) => {
      const of = (status) => fonts.fonts.filter((f) => f[platform] === status).length;
      return `| ${platform} | ${of('system')} | ${of('downloadable')} | ${of('document')} |`;
    });
    lines.push(
      '### Apple system fonts',
      '',
      `[\`apple-fonts.yaml\`](${fileLink('examples/compliance/code-rules/apple-fonts.yaml')}) is a snapshot of [Apple's system fonts list](${fonts.source}) taken ${fonts.fetched}: ${fonts.fonts.length} fonts. \`mise run apple-fonts\` refreshes it, and a weekly workflow opens a pull request when Apple's page changes. See [Apple's system fonts list](/commands/fonts#apple-s-system-fonts-list).`,
      '',
      '| Platform | System | Downloadable | Document |',
      '|:---|---:|---:|---:|',
      ...rows,
      ''
    );
  }
  return lines;
}

function page() {
  const github = `${REPO}/tree/v${versionPlaceholder}/examples/compliance`;
  return [
    '<!-- Generated by docs/scripts/generate-compliance-examples.mjs from examples/compliance/. Edit those files, then run the script; do not edit this page by hand. -->',
    '',
    '# Example rulebook and code rules',
    '',
    `appitool ships no rules of its own: [\`compliance check\`](/commands/compliance) reads a rulebook (\`--rulebook\`) and code rules (\`--code-rules\`) from folders or git URLs. The repository has a working set of both in [\`examples/compliance\`](${REPO}/tree/main/examples/compliance), listed on this page. Use them as they are, or copy them into your own repository and change what your apps need.`,
    '',
    '```bash-vue',
    '# From a clone of the appitool repository',
    'appitool compliance check \\',
    '  --rulebook examples/compliance/rulebook \\',
    '  --code-rules examples/compliance/code-rules',
    '',
    '# Straight from GitHub, pinned to this release',
    'appitool compliance check \\',
    `  --rulebook ${github}/rulebook \\`,
    `  --code-rules ${github}/code-rules`,
    '```',
    '',
    'The same values work in `APPITOOL_COMPLIANCE_RULEBOOK` and `APPITOOL_COMPLIANCE_CODE_RULES`, or as `rulebook` and `codeRules` in `.compliance.json`. A URL is cloned for the run and deleted after it.',
    '',
    ...rulebookSection(),
    '',
    '## Code rules',
    '',
    `[\`examples/compliance/code-rules\`](${REPO}/tree/main/examples/compliance/code-rules) holds the files the code checker reads (see [The code rules folder](/commands/compliance#the-code-rules-folder)). \`signals.yaml\` and \`capabilities.yaml\` are required; the others are read when present.`,
    '',
    ...signalsSection(),
    '',
    ...capabilitiesSection(),
    '',
    ...optionalSection(),
  ].join('\n').replace(/\n{3,}/g, '\n\n').trimEnd() + '\n';
}

const content = page();
const previous = fs.existsSync(outFile) ? fs.readFileSync(outFile, 'utf8') : '';
if (content !== previous) fs.writeFileSync(outFile, content);
console.log(`${path.relative(repoRoot, outFile)}: ${content === previous ? 'unchanged' : 'written'}`);
