const encoder = new TextEncoder();
const decoder = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });
function output(log) {
  const stream = new TextDecoder('utf-8', { ignoreBOM: true });
  const newline = String.fromCharCode(10);
  let pending = '';
  return bytes => {
    const lines = stream.decode(bytes, { stream: bytes !== undefined }).split(newline);
    lines[0] = pending + lines[0];
    pending = lines.pop();
    for (const line of lines) log(line);
    if (bytes === undefined && pending) {
      const last = pending;
      pending = '';
      log(last);
    }
  };
}
function view(memory, address, length) {
  return new Uint8Array(memory.buffer, Number(address) >>> 0, Number(length) >>> 0);
}
function scalar(kind, value) {
  if (kind === 'u8-bool') {
    if (typeof value !== 'boolean') throw new TypeError('Expected a boolean');
    return Number(value);
  }
  if (kind === 'f32' || kind === 'f64') {
    if (typeof value !== 'number') throw new TypeError('Expected a number');
    return value;
  }
  const bits = Number(kind.slice(1));
  if (typeof value === 'number') {
    if (!Number.isInteger(value)) throw new TypeError('Expected an integer');
    if (!Number.isSafeInteger(value)) throw new RangeError('Use a bigint for large integers');
  } else if (bits !== 64 || typeof value !== 'bigint') {
    throw new TypeError('Expected an integer for ' + kind);
  }
  const integer = BigInt(value);
  const narrow = kind[0] === 'u' ? BigInt.asUintN : BigInt.asIntN;
  if (narrow(bits, integer) !== integer) throw new RangeError('Outside the range of ' + kind);
  return bits === 64 ? integer : value;
}

export async function load(bytes) {
  if (bytes === undefined) {
    const response = await fetch(new URL(encodeURIComponent(file), import.meta.url));
    if (!response.ok) throw new Error('HTTP ' + response.status);
    bytes = new Uint8Array(await response.arrayBuffer());
  }
  let busy = false, failure;
  const stdout = output(line => console.log(line)), stderr = output(line => console.error(line));
  const { instance } = await WebAssembly.instantiate(bytes, { abla_host: {
    panic(p, n) {
      failure = new Error('Abla panic');
      failure.message = new TextDecoder().decode(view(w.memory, p, n)) || 'Abla panic';
    },
    write(fd, p, n) {
      (fd === 2 ? stderr : stdout)(view(w.memory, p, n));
      return n >>> 0;
    }
  }});
  const w = instance.exports;
  function result(kind, value) {
    if (kind === 'owned-bytes-handle') {
      try {
        return decoder.decode(view(w.memory, w.abla_owned_bytes_data(value), w.abla_owned_bytes_length(value)));
      } finally {
        if (!failure) w.abla_owned_bytes_release(value);
      }
    }
    if (kind === 'u8-bool') return Boolean(value);
    if (kind === 'u32') return value >>> 0;
    if (kind === 'u64') value = BigInt.asUintN(64, value);
    if (typeof value === 'bigint' && Number.isSafeInteger(Number(value))) return Number(value);
    return value;
  }
  const guest = Object.create(null);
  for (const [name, returns, kinds] of signatures) {
    guest[name] = (...args) => {
      if (failure) throw failure;
      if (busy) throw new Error('Cannot re-enter an active Abla call');
      if (args.length !== kinds.length) throw new TypeError('Wrong argument count for ' + name);
      busy = true;
      const inputs = [], params = [];
      try {
        for (const [i, kind] of kinds.entries()) {
          if (kind !== 'bytes') {
            params.push(scalar(kind, args[i]));
            continue;
          }
          if (typeof args[i] !== 'string') throw new TypeError('Expected a string');
          const data = encoder.encode(args[i]);
          const length = BigInt(data.length);
          const address = length ? w.abla_js_alloc(length) : 0n;
          if (address) {
            inputs.push(address);
            view(w.memory, address, length).set(data);
          }
          params.push(Number(address) >>> 0, length);
        }
        let value;
        try {
          value = w[name](...params);
        } catch (error) {
          // A host exception or stack overflow can unwind the guest just
          // like a trap. Never enter that instance again, even for cleanup.
          failure ??= error instanceof Error ? error : new Error('Abla call failed', { cause: error });
          throw failure;
        }
        return result(returns, value);
      } catch (error) {
        if (error instanceof WebAssembly.RuntimeError && !failure)
          failure = new Error('Abla module trapped. Reload it to continue.', { cause: error });
        throw failure || error;
      } finally {
        try {
          if (!failure) for (const address of inputs) w.abla_js_free(address);
          stdout();
          stderr();
        } catch (error) {
          throw failure || error;
        } finally {
          busy = false;
        }
      }
    };
  }
  return guest;
}
