//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

// Names that Emscripten 2 gave to the page and Emscripten 5 no longer gives, kept for the JS plugins that use them.
// The others of that kind are still in Emscripten: gmake/build_app.sh asks for them.
var pluginNamesLibrary =
{
	$jsOldPluginNames__deps: ['$addRunDependency', '$asyncLoad', '$Browser', '$FS_createDataFile', '$PATH', '$PATH_FS', '$preloadPlugins',
		'$removeRunDependency'],
	$jsOldPluginNames__postset: 'jsOldPluginNames();',
	$jsOldPluginNames: function () {
		// A value read each time, until a script gives the name a value of its own.
		var define = function (object, name, read) {
			Reflect.defineProperty(object, name, {
				configurable: true,
				enumerable: true,
				get: read,
				set: function (value) {
					Object.defineProperty(object, name, { configurable: true, enumerable: true, writable: true, value: value });
				}
			});
		};
		// The memory gets another buffer each time it grows. A page that declares its own `buffer`, before or after this, keeps it.
		define(window, 'buffer', function () { return wasmMemory ? wasmMemory.buffer : undefined; });
		// What the .wasm exports. Its short names change with each build of the template, as they always did.
		define(Module, 'asm', function () { return wasmExports; });

		// Not asked for in build_app.sh: that would also make a global of this name, which Emscripten 2 did not have.
		Module['setCanvasSize'] = Browser.setCanvasSize;

		// The page starts the app by itself, and this never started it twice.
		Module['run'] = function () {
			if (!wasmExports || runDependencies > 0) {
				return;
			}
			preRun();
			if (runDependencies == 0 && Module['setStatus']) {
				Module['setStatus']('Running...');
				setTimeout(function () {
					setTimeout(function () { Module['setStatus'](''); }, 1);
				}, 1);
			}
		};

		Module['preloadedImages'] = Browser.preloadedImages;
		Module['preloadedAudios'] = Browser.preloadedAudios;

		// Emscripten's own one makes every file later, and hands bytes in a .webp to the browser, which may not read that format.
		Module['FS_createPreloadedFile'] = function (parent, name, url, canRead, canWrite, onload, onerror, dontCreateFile, canOwn, preFinish) {
			Browser.init();
			var path = name ? PATH_FS.resolve(PATH.join2(parent, name)) : parent;
			var dependency = 'cp ' + path;
			var create = function (bytes) {
				if (preFinish) preFinish();
				if (!dontCreateFile) FS_createDataFile(parent, name, bytes, canRead, canWrite, canOwn);
				if (onload) onload();
				removeRunDependency(dependency);
			};
			var fail = function () {
				if (onerror) onerror();
				removeRunDependency(dependency);
			};
			// Out of the promise, so that it reaches window.onerror, as before.
			var raise = function (error) {
				setTimeout(function () { throw error; });
			};
			var prepare = function (bytes) {
				var plugin = !/\.webp$/i.test(path) && preloadPlugins.find(function (p) { return p['canHandle'](path); });
				if (plugin) {
					plugin['handle'](bytes, path).then(create, fail).catch(raise);
				} else {
					create(bytes);
				}
			};
			addRunDependency(dependency);
			if (typeof url == 'string') {
				asyncLoad(url).then(prepare, onerror && function () { onerror(); }).catch(raise);
			} else {
				prepare(url);
			}
		};
	}
};

mergeInto(LibraryManager.library, pluginNamesLibrary);
