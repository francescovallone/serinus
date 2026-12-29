// Compiles a dart2wasm-generated main module from `source` which can then
// be instantiated via the `instantiate` method.
//
// `source` needs to be a `Response` object (or promise thereof) e.g. created
// via the `fetch()` JS API.
export async function compileStreaming(source) {
  const builtins = {builtins: ['js-string']};
  return new CompiledApp(
      await WebAssembly.compileStreaming(source, builtins), builtins);
}

// Compiles a dart2wasm-generated wasm module from `bytes` which is then
// instantiable via the `instantiate` method.
export async function compile(bytes) {
  const builtins = {builtins: ['js-string']};
  return new CompiledApp(await WebAssembly.compile(bytes, builtins), builtins);
}

class CompiledApp {
  constructor(module, builtins) {
    this.module = module;
    this.builtins = builtins;
  }

  // The second argument is an options object containing:
  // `loadDeferredModules` is a JS function that takes an array of module names
  //   matching wasm files produced by the dart2wasm compiler. It also takes a
  //   callback that should be invoked for each loaded module with 2 arguments:
  //   (1) the module name, (2) the loaded module in a format supported by
  //   `WebAssembly.compile` or `WebAssembly.compileStreaming`. The callback
  //   returns a Promise that resolves when the module is instantiated.
  //   loadDeferredModules should return a Promise that resolves when all the
  //   modules have been loaded and the callback promises have resolved.
  // `loadDeferredId` is a JS function that takes load ID produced by the
  //   compiler when the `use-load-ids` option is passed. Each load ID maps to
  //   one or more wasm files as specified in the emitted JSON file. It also
  //   takes a callback that should be invoked for each loaded module with 2
  //   arguments: (1) the module name, (2) the loaded module in a format
  //   supported by `WebAssembly.compile` or `WebAssembly.compileStreaming`.
  //   The callback returns a Promise that resolves when the module is
  //   instantiated.
  //   loadDeferredId should return a Promise that resolves when all the
  //   modules have been loaded and the callback promises have resolved.
  async instantiate(additionalImports, {loadDeferredModules, loadDeferredId} = {}) {
    let dartInstance;

    // Prints to the console
    function printToConsole(value) {
      if (typeof dartPrint == "function") {
        dartPrint(value);
        return;
      }
      if (typeof console == "object" && typeof console.log != "undefined") {
        console.log(value);
        return;
      }
      if (typeof print == "function") {
        print(value);
        return;
      }

      throw "Unable to print message: " + value;
    }

    // A special symbol attached to functions that wrap Dart functions.
    const jsWrappedDartFunctionSymbol = Symbol("JSWrappedDartFunction");

    function finalizeWrapper(dartFunction, wrapped) {
      wrapped.dartFunction = dartFunction;
      wrapped[jsWrappedDartFunctionSymbol] = true;
      return wrapped;
    }

    // Imports
    const dart2wasm = {
            AB: (x0,x1) => { x0.lastIndex = x1 },
      B: s => printToConsole(s),
      BB: (s, m) => {
        try {
          return new RegExp(s, m);
        } catch (e) {
          return String(e);
        }
      },
      C: Function.prototype.call.bind(Number.prototype.toString),
      CB: o => o instanceof RegExp,
      D: Function.prototype.call.bind(BigInt.prototype.toString),
      DB: o => o,
      E: (exn) => {
        let stackString = exn.toString();
        let frames = stackString.split('\n');
        let drop = 4;
        if (frames[0].startsWith('Error')) {
            drop += 1;
        }
        return frames.slice(drop).join('\n');
      },
      EB: o => {
        if (o === undefined || o === null) return 0;
        if (typeof o === 'boolean') return 1;
        return 2;
      },
      F: () => new Error().stack,
      FB: x0 => x0.dotAll,
      G: s => JSON.stringify(s),
      GB: x0 => x0.unicode,
      H: Function.prototype.call.bind(Number.prototype.toString),
      HB: x0 => x0.ignoreCase,
      I: Function.prototype.call.bind(String.prototype.indexOf),
      IB: x0 => x0.multiline,
      J: (exn) => {
        if (exn instanceof Error) {
          return exn.stack;
        } else {
          return null;
        }
      },
      JB: (o, p, r) => o.replaceAll(p, () => r),
      K: o => o === undefined,
      KB: (x0,x1) => x0.test(x1),
      L: o => String(o),
      LB: (string, token) => string.split(token),
      M: (wasmFunction,f) => finalizeWrapper(f, function(x0,x1) { return wasmFunction(f,arguments.length,x0,x1) }),
      MB: o => o instanceof Array,
      N: (wasmFunction,f) => finalizeWrapper(f, function(x0,x1) { return wasmFunction(f,arguments.length,x0,x1) }),
      NB: (a, i) => a.push(i),
      O: (wasmFunction,f) => finalizeWrapper(f, function(x0) { return wasmFunction(f,arguments.length,x0) }),
      OB: (a, i) => a[i],
      P: b => !!b,
      PB: (a, i, v) => a[i] = v,
      Q: () => globalThis,
      QB: a => a.length,
      R: (wasmFunction,f) => finalizeWrapper(f, function(x0,x1) { return wasmFunction(f,arguments.length,x0,x1) }),
      RB: s => s.trim(),
      S: x0 => new Promise(x0),
      SB: s => s.toUpperCase(),
      T: (c) =>
      queueMicrotask(() => dartInstance.exports.$invokeCallback(c)),
      TB: (s) => +s,
      U: (x0,x1,x2) => x0.call(x1,x2),
      UB: (x0,x1) => x0[x1],
      V: (o,s,v) => o[s] = v,
      VB: x0 => x0.length,
      W: () => Symbol("jsBoxedDartObjectProperty"),
      WB: x0 => x0.index,
      X: (constructor, args) => {
        const factoryFunction = constructor.bind.apply(
            constructor, [null, ...args]);
        return new factoryFunction();
      },
      XB: (x0,x1) => x0.exec(x1),
      Y: x0 => new Array(x0),
      YB: x0 => x0.flags,
      Z: o => [o],
      ZB: s => new Date(s * 1000).getTimezoneOffset() * 60,
      a: (o0, o1) => [o0, o1],
      aB: Date.now,
      b: (o0, o1, o2) => [o0, o1, o2],
      bB: (a, s) => a.join(s),
      c: (o0, o1, o2, o3) => [o0, o1, o2, o3],
      cB: (a, l) => a.length = l,
      d: (x0,x1,x2) => { x0[x1] = x2 },
      dB: (a, i) => a.splice(i, 1),
      e: o => o,
      eB: (a, s, e) => a.slice(s, e),
      f: (o, p) => o[p],
      fB: s => s.trimLeft(),
      g: (l, r) => l === r,
      gB: (o, p, v) => o[p] = v,
      h: x0 => x0.random(),
      hB: () => ({}),
      i: o => o,
      j: o => {
        if (o === undefined || o === null) return 0;
        if (typeof o === 'number') return 1;
        return 2;
      },
      k: () => globalThis.Math,
      l: (s, p, i) => s.lastIndexOf(p, i),
      m: (string, times) => string.repeat(times),
      n: s => {
        if (!/^\s*[+-]?(?:Infinity|NaN|(?:\.\d+|\d+(?:\.\d*)?)(?:[eE][+-]?\d+)?)\s*$/.test(s)) {
          return NaN;
        }
        return parseFloat(s);
      },
      o: (d, digits) => d.toFixed(digits),
      p: () => typeof dartUseDateNowForTicks !== "undefined",
      q: () => Date.now(),
      r: () => 1000 * performance.now(),
      s: (decoder, codeUnits) => decoder.decode(codeUnits),
      t: (o, start, length) => new Uint8Array(o.buffer, o.byteOffset + start, length),
      u: () => new TextDecoder("utf-8", {fatal: true}),
      v: () => new TextDecoder("utf-8", {fatal: false}),
      w: (jsArray, jsArrayOffset, wasmArray, wasmArrayOffset, length) => {
        const setValue = dartInstance.exports.$wasmI8ArraySet;
        for (let i = 0; i < length; i++) {
          setValue(wasmArray, wasmArrayOffset + i, jsArray[jsArrayOffset + i]);
        }
      },
      x: Function.prototype.call.bind(String.prototype.toLowerCase),
      y: Object.is,
      z: (o, p, r) => o.replace(p, () => r),

    };

    const baseImports = {
      dart2wasm: dart2wasm,
      Math: Math,
      Date: Date,
      Object: Object,
      Array: Array,
      Reflect: Reflect,
      WebAssembly: {
        JSTag: WebAssembly.JSTag,
      },
      "": new Proxy({}, { get(_, prop) { return prop; } }),

    };

    const jsStringPolyfill = {
      "charCodeAt": (s, i) => s.charCodeAt(i),
      "compare": (s1, s2) => {
        if (s1 < s2) return -1;
        if (s1 > s2) return 1;
        return 0;
      },
      "concat": (s1, s2) => s1 + s2,
      "equals": (s1, s2) => s1 === s2,
      "fromCharCode": (i) => String.fromCharCode(i),
      "length": (s) => s.length,
      "substring": (s, a, b) => s.substring(a, b),
      "fromCharCodeArray": (a, start, end) => {
        if (end <= start) return '';

        const read = dartInstance.exports.$wasmI16ArrayGet;
        let result = '';
        let index = start;
        const chunkLength = Math.min(end - index, 500);
        let array = new Array(chunkLength);
        while (index < end) {
          const newChunkLength = Math.min(end - index, 500);
          for (let i = 0; i < newChunkLength; i++) {
            array[i] = read(a, index++);
          }
          if (newChunkLength < chunkLength) {
            array = array.slice(0, newChunkLength);
          }
          result += String.fromCharCode(...array);
        }
        return result;
      },
      "intoCharCodeArray": (s, a, start) => {
        if (s === '') return 0;

        const write = dartInstance.exports.$wasmI16ArraySet;
        for (var i = 0; i < s.length; ++i) {
          write(a, start++, s.charCodeAt(i));
        }
        return s.length;
      },
      "test": (s) => typeof s == "string",
    };


    

    dartInstance = await WebAssembly.instantiate(this.module, {
      ...baseImports,
      ...additionalImports,
      
      "wasm:js-string": jsStringPolyfill,
    });

    return new InstantiatedApp(this, dartInstance);
  }
}

class InstantiatedApp {
  constructor(compiledApp, instantiatedModule) {
    this.compiledApp = compiledApp;
    this.instantiatedModule = instantiatedModule;
  }

  // Call the main function with the given arguments.
  invokeMain(...args) {
    this.instantiatedModule.exports.$invokeMain(args);
  }
}
