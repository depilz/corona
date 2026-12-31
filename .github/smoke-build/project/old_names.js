// A JS plugin that uses each old Emscripten name kept for plugins (platform/emscripten/Rtt_EmscriptenPluginNames.js).
// A name that is missing or answers wrong stops this script, and with it the project's line.
window.old_names = (function () {
	function check(right, name) {
		if (!right) throw new Error('old Emscripten name: ' + name);
	}
	function read(address) {
		var text = UTF8ToString(address);
		Module._free(address);
		return text;
	}

	var size = buffer.byteLength;
	Module._free(Module._malloc(size));	// the memory has to grow
	check(buffer.byteLength > size && buffer === Module.HEAPU8.buffer, 'buffer');
	check(Object.keys(Module.asm).some(function (key) { return Module.asm[key].buffer === buffer; }), 'Module.asm');

	check(read(allocate([111, 107, 0], ALLOC_NORMAL)) === 'ok', 'allocate');
	check(read(allocateUTF8('\u00f1')) === '\u00f1', 'allocateUTF8');
	var stack = stackSave();
	check(UTF8ToString(allocateUTF8OnStack('\u00f1')) === '\u00f1' && stackSave() < stack, 'allocateUTF8OnStack');
	check(allocate([0], ALLOC_STACK) === stackSave(), 'ALLOC_STACK');
	var address = stackAlloc(4);
	writeAsciiToMemory('abc', address);
	check(UTF8ToString(address) === 'abc', 'writeAsciiToMemory');
	stackRestore(stack);
	check(Module.stackSave() === stack && Module.stackAlloc(16) < stack, 'Module.stackAlloc');
	Module.stackRestore(stack);
	check(stackSave() === stack, 'Module.stackRestore');
	check(typeof stackTrace() === 'string', 'stackTrace');
	check(typeof getTempRet0() === 'number', 'getTempRet0');
	['ji', 'jiji', 'iiiiij', 'iiiiijj', 'iiiiiijj', 'viijii'].forEach(function (signature) {
		check(typeof Module['dynCall_' + signature] === 'function', 'Module.dynCall_' + signature);
	});

	var width = Module.canvas.width, height = Module.canvas.height;
	Module.setCanvasSize(20, 10, true);
	check(Module.canvas.width === 20 && Module.canvas.height === 10, 'Module.setCanvasSize');
	Module.setCanvasSize(width, height, true);
	Module.FS_createPreloadedFile('/', 'old_names.bin', new Uint8Array(3), true, true);
	check(FS.readFile('/old_names.bin').length === 3, 'Module.FS_createPreloadedFile');
	check(typeof Module.preloadedImages === 'object' && typeof Module.preloadedAudios === 'object', 'Module.preloadedImages');
	Module.run();	// the app already runs, so this only sets the page's status
	return {};
})();
