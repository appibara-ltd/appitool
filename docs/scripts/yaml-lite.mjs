// A small YAML reader for the example compliance files: block mappings and sequences, flow
// mappings `{ a: b }` and sequences `[a, b]`, plain, single- and double-quoted scalars, and
// comments. Anchors, tags, multi-document files and block scalars (`|`, `>`) are not supported
// and are reported as errors, so a file that needs them fails loudly instead of being misread.
// Uses only Node.js built-in modules (the docs scripts have no YAML dependency).

export function parseYAML(text, name = 'input') {
  const lines = [];
  text.split(/\r?\n/).forEach((raw, index) => {
    const content = stripComment(raw);
    if (content.trim() === '' || content.trim() === '---') return;
    const indent = content.length - content.trimStart().length;
    lines.push({ indent, text: content.trim(), number: index + 1 });
  });
  const fail = (line, message) => {
    throw new Error(`${name}:${line?.number ?? 'end'}: ${message}`);
  };
  let position = 0;

  function block(indent) {
    const line = lines[position];
    if (!line || line.indent < indent) return null;
    return line.text.startsWith('- ') || line.text === '-' ? sequence(line.indent) : mapping(line.indent);
  }

  function sequence(indent) {
    const out = [];
    while (position < lines.length && lines[position].indent === indent && (lines[position].text.startsWith('- ') || lines[position].text === '-')) {
      const line = lines[position];
      const rest = line.text === '-' ? '' : line.text.slice(2).trim();
      if (rest === '') {
        position += 1;
        out.push(block(indent + 1));
      } else if (isKeyValue(rest)) {
        // `- key: value` starts a mapping whose other keys sit at the column after "- ".
        const column = indent + 2 + (line.text.slice(2).length - line.text.slice(2).trimStart().length);
        lines[position] = { ...line, indent: column, text: rest };
        out.push(mapping(column));
      } else {
        position += 1;
        out.push(scalarOrFlow(continued(rest, line), line));
      }
    }
    return out;
  }

  function mapping(indent) {
    const out = {};
    while (position < lines.length && lines[position].indent === indent) {
      const line = lines[position];
      if (line.text.startsWith('- ')) break;
      const split = splitKey(line.text);
      if (!split) fail(line, `expected "key: value", found ${line.text}`);
      const [key, rest] = split;
      position += 1;
      if (rest === '') {
        const next = lines[position];
        // A sequence may sit at the key's own column.
        if (next && (next.indent > indent || (next.indent === indent && next.text.startsWith('- ')))) out[key] = block(next.indent);
        else out[key] = null;
      } else {
        if (/^[|>][+-]?\d*$/.test(rest)) fail(line, 'block scalars are not supported');
        if (/^[&*!]/.test(rest)) fail(line, 'anchors, aliases and tags are not supported');
        out[key] = scalarOrFlow(continued(rest, line), line);
      }
    }
    if (position < lines.length && lines[position].indent > indent) fail(lines[position], 'unexpected indentation');
    return out;
  }

  // A flow collection may go on over the next, more indented lines until its brackets close.
  function continued(text, line) {
    if (!/^[\[{]/.test(text)) return text;
    let joined = text;
    while (depth(joined) > 0) {
      const next = lines[position];
      if (!next || next.indent <= line.indent) fail(line, 'unclosed flow collection');
      joined += ' ' + next.text;
      position += 1;
    }
    return joined;
  }

  function scalarOrFlow(text, line) {
    const reader = { text, index: 0 };
    const value = flowValue(reader, line, false);
    skipSpaces(reader);
    if (reader.index < text.length) fail(line, `unexpected text after a value: ${text.slice(reader.index)}`);
    return value;
  }

  function flowValue(reader, line, inFlow) {
    skipSpaces(reader);
    const char = reader.text[reader.index];
    if (char === '{') {
      reader.index += 1;
      const out = {};
      for (;;) {
        skipSpaces(reader);
        if (reader.text[reader.index] === '}') { reader.index += 1; return out; }
        const key = flowScalar(reader, line, true);
        skipSpaces(reader);
        if (reader.text[reader.index] !== ':') fail(line, `expected ":" after ${key}`);
        reader.index += 1;
        out[key] = flowValue(reader, line, true);
        skipSpaces(reader);
        const separator = reader.text[reader.index];
        reader.index += 1;
        if (separator === '}') return out;
        if (separator !== ',') fail(line, 'expected "," or "}" in a flow mapping');
      }
    }
    if (char === '[') {
      reader.index += 1;
      const out = [];
      for (;;) {
        skipSpaces(reader);
        if (reader.text[reader.index] === ']') { reader.index += 1; return out; }
        out.push(flowValue(reader, line, true));
        skipSpaces(reader);
        const separator = reader.text[reader.index];
        reader.index += 1;
        if (separator === ']') return out;
        if (separator !== ',') fail(line, 'expected "," or "]" in a flow sequence');
      }
    }
    return typed(flowScalar(reader, line, inFlow), reader.lastQuoted);
  }

  function flowScalar(reader, line, inFlow) {
    const { text } = reader;
    const quote = text[reader.index];
    reader.lastQuoted = false;
    if (quote === '"' || quote === "'") {
      let out = '';
      reader.index += 1;
      while (reader.index < text.length) {
        const char = text[reader.index];
        if (quote === "'" && char === "'" && text[reader.index + 1] === "'") { out += "'"; reader.index += 2; continue; }
        if (char === quote) { reader.index += 1; reader.lastQuoted = true; return out; }
        if (quote === '"' && char === '\\') {
          const next = text[reader.index + 1];
          out += { n: '\n', t: '\t', '"': '"', '\\': '\\', '/': '/' }[next] ?? next;
          reader.index += 2;
          continue;
        }
        out += char;
        reader.index += 1;
      }
      fail(line, 'unterminated quoted string');
    }
    let end = reader.index;
    while (end < text.length) {
      const char = text[end];
      if (inFlow && (char === ',' || char === '}' || char === ']')) break;
      if (char === ':' && (end + 1 === text.length || text[end + 1] === ' ')) {
        if (inFlow) break;
      }
      end += 1;
    }
    const value = text.slice(reader.index, end).trim();
    reader.index = end;
    return value;
  }

  const result = block(0);
  if (position < lines.length) fail(lines[position], 'unexpected indentation');
  return result;
}

function typed(value, quoted) {
  if (quoted) return value;
  if (value === '' || value === '~' || value === 'null') return null;
  if (value === 'true') return true;
  if (value === 'false') return false;
  if (/^-?\d+$/.test(value)) return Number(value);
  if (/^-?\d+\.\d+$/.test(value)) return Number(value);
  return value;
}

/// Open brackets minus closed ones, outside quotes.
function depth(text) {
  let count = 0;
  let quote = null;
  for (let index = 0; index < text.length; index += 1) {
    const char = text[index];
    if (quote) {
      if (quote === '"' && char === '\\') index += 1;
      else if (char === quote) quote = null;
    } else if (char === '"' || char === "'") quote = char;
    else if (char === '[' || char === '{') count += 1;
    else if (char === ']' || char === '}') count -= 1;
  }
  return count;
}

function skipSpaces(reader) {
  while (reader.text[reader.index] === ' ' || reader.text[reader.index] === '\t') reader.index += 1;
}

/// `key: rest` outside quotes and brackets, or null.
function splitKey(text) {
  let quote = null;
  for (let index = 0; index < text.length; index += 1) {
    const char = text[index];
    if (quote) {
      if (char === quote) quote = null;
      continue;
    }
    if (char === '"' || char === "'") {
      if (index === 0) quote = char;
      continue;
    }
    if (char === '{' || char === '[') return null;
    if (char === ':' && (index + 1 === text.length || text[index + 1] === ' ')) {
      let key = text.slice(0, index).trim();
      if (/^(['"]).*\1$/.test(key)) key = key.slice(1, -1);
      return [key, text.slice(index + 1).trim()];
    }
  }
  return null;
}

function isKeyValue(text) {
  return splitKey(text) !== null;
}

/// The line without a trailing comment: `#` at the start or after a space, outside quotes.
function stripComment(line) {
  let quote = null;
  for (let index = 0; index < line.length; index += 1) {
    const char = line[index];
    if (quote) {
      if (quote === '"' && char === '\\') { index += 1; continue; }
      if (char === quote) quote = null;
      continue;
    }
    if ((char === '"' || char === "'") && (index === 0 || /[\s:\[{,-]/.test(line[index - 1]))) { quote = char; continue; }
    if (char === '#' && (index === 0 || /\s/.test(line[index - 1]))) return line.slice(0, index).trimEnd();
  }
  return line.trimEnd();
}
