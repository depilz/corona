-- Draws one text at a time and saves its picture and its numbers in the documents folder. See README.md.

-- The name says the paragraphs' directions: "rtl" and "ltr" when all have the same one, "mix" when they do not.
local texts = {
	{ "ltr-latin", "The quick cat jumps, again and again: fjord JÅgy {Qp} Wf/j" },
	{ "ltr-accents", "Élan, ÅÄÖ, Çigköfte, señor: où est l'été? ŻÓŁĆ İstanbul" },
	{ "ltr-vietnamese", "Ẫm Ỗ Ữ Ấn Ổ Ỵ: Tiếng Việt rất dễ, đúng không?" },
	{ "ltr-russian", "Ёжик, Йод и щука: съешь же ещё булок да выпей чаю!" },
	{ "ltr-greek", "Ώρα για Ϋ γλώσσα: ΐ ΰ Άλφα, η γρήγορη αλεπού!" },
	{ "ltr-hindi", "हिन्दी में खेलें और सीखें: कूँ र्त्स्न्य हर सुबह!" },
	{ "ltr-thai", "ปั๊มน้ำ กี่ที่ ญี่ปุ่น ฎู ฐู เรียนภาษาอังกฤษ" },
	{ "ltr-khmer", "ភាសាខ្មែរ ស្ត្រី ក្រៅ ញ៉ាំ ទឹកជ្រុះ រៀងរាល់ព្រឹក" },
	{ "ltr-chinese-simplified", "你好，一起来学英语吧！孩子们每天早上玩耍。龘" },
	{ "ltr-chinese-traditional", "你好，一起來學英語吧！孩子們每天早上玩耍。灣" },
	{ "ltr-japanese", "こんにちは、ガギグ日本語でべんきょう！「おはよう」" },
	{ "ltr-korean", "안녕하세요, 같이 영어를 배워요! 선생님께서 말씀하셨습니다 뷁" },
	{ "rtl-arabic", "مرحبا بك في المدينة، هيا نلعب معا كل صباح!" },
	{ "rtl-arabic-marks", "بِسْمِ ٱللَّٰهِ إِلَيْكُمْ أُحِبُّكَ جِدًّا ٱلْقِطَّةُ تُحِبُّ ٱلْحَلِيبَ" },
	{ "rtl-hebrew", "שלום לכולם, בואו נשחק ביחד בגן בכל בוקר!" },
	{ "rtl-hebrew-marks", "שָׁלוֹם יְלָדִים לּ וֹ לֻ שָׁלוֹם יְלָדִים" },
	{ "rtl-with-latin", "מצא את Level 123 עכשיו וקבל 350 נקודות!" },
	{ "rtl-latin-end", "تعلم مع القطة كل يوم Level 3.0." },
	{ "rtl-digits-first", "123 مرحبا بك في المدينة، هيا نلعب!" },
	{ "ltr-with-hebrew", "Level 3: שלום לכולם, play again and again!" },
	{ "ltr-digits-only", "12 + 3 = 15, 350 / 7 = 50!" },
	{ "ltr-emoji", "😀🎉🐱" },
	{ "ltr-emoji-inside", "Great job 🎉 keep going 🐱 tonight!" },
	{ "ltr-emoji-joined", "👩‍🚀 👨‍👩‍👧‍👦 🇪🇸 🇯🇵 👍🏽 👍🏿" },
	{ "rtl-emoji", "أحسنت 🎉 هيا نلعب معا 🐱" },
	{ "ltr-symbols", "I ♥ cats ☀ ☺ ❤ too" },
	{ "ltr-symbols-dark", "Done ✔️ ©️ ®️ ™️ ✖️ ➕ ➖ ➗ 〰️ end" },
	{ "ltr-plain-form", "Plain ❤︎ ☀︎ ✔︎ form" },
	{ "ltr-space", " " },
	{ "ltr-trailing-space", "Trailing spaces   " },
	{ "ltr-tab", "One\ttwo\tthree" },
	{ "ltr-newline", "First line\nSecond, longer line" },
	{ "ltr-newline-around", "\nTitle\n" },
	{ "ltr-space-before-newline", "Hello \nworld and more" },
	{ "rtl-newline", "שלום לכולם\nבואו!" },
	{ "mix-newline", "Hello there, cat\nمرحبا بك\n12 + 3\nבואו נשחק" },
	{ "mix-crlf", "Hello there, cat\r\nمرحبا بك\r\nBye" },
	{ "mix-cr", "Hello there, cat\rمرحبا بك\rBye" },
	{ "mix-line-separator", "Hello there, cat\226\128\168مرحبا بك\226\128\168Bye" },
	{ "mix-paragraph-separator", "Hello there, cat\226\128\169مرحبا بك\226\128\169Bye" },
}
local fonts = { { "system", native.systemFont }, { "bold", native.systemFontBold } }
local sizes = { 14, 25, 48 }
local widths = { 0, 180, 420 }
local aligns = { "left", "center", "right", "start", "end" }
local PER_FRAME = 4

local rows = {}
for _, text in ipairs( texts ) do
	for _, font in ipairs( fonts ) do
		for _, size in ipairs( sizes ) do
			for _, width in ipairs( widths ) do
				for _, align in ipairs( aligns ) do
					rows[#rows + 1] = { text = text, font = font, size = size, width = width, height = 0, align = align, scale = 1 }
				end
			end
		end
	end
	rows[#rows + 1] = { text = text, font = fonts[1], size = 25, width = 180, height = 48, align = "left", scale = 1 }
	rows[#rows + 1] = { text = text, font = fonts[1], size = 25, width = 0, height = 0, align = "left", scale = 2 }
end

local file = assert( io.open( system.pathForFile( "rows.tsv", system.DocumentsDirectory ), "w" ) )
local plant = require( "plant" )
display.setStatusBar( display.HiddenStatusBar )

local function draw( row, index )
	local object = display.newText{
		text = row.text[2], font = row.font[2], fontSize = row.size, align = row.align,
		width = row.width > 0 and row.width or nil, height = row.height > 0 and row.height or nil,
	}
	object.anchorX, object.anchorY = 0, 0
	object.xScale, object.yScale = row.scale, row.scale
	-- An invisible frame shows the ink outside the text's box, which reaches one font size at most.
	local pixelX, pixelY = display.contentScaleX, display.contentScaleY
	local margin = row.scale * ( math.ceil( row.size / pixelX ) + 2 )
	local bounds = object.contentBounds
	local group = display.newGroup()
	local frame = display.newRect( group, 0, 0, bounds.xMax - bounds.xMin + 2 * margin * pixelX, bounds.yMax - bounds.yMin + 2 * margin * pixelY )
	frame.anchorX, frame.anchorY = 0, 0
	frame:setFillColor( 0, 0, 0, 0 )
	group:insert( object )
	object.x, object.y = margin * pixelX, margin * pixelY
	if index == plant.row then
		if plant.kind == "shift" then
			object.x = object.x + pixelX
		else
			object:setFillColor( 254 / 255 )
		end
	end
	local id = ( "%s.%s.%d.w%d%s.%s%s" ):format( row.text[1], row.font[1], row.size, row.width,
		row.height > 0 and "h" .. row.height or "", row.align, row.scale > 1 and ".x" .. row.scale or "" )
	display.save( group, { filename = index .. ".png", baseDir = system.DocumentsDirectory, captureOffscreenArea = true } )
	file:write( ( "%d\t%s\t%.3f\t%.3f\t%.3f\t%d\n" ):format( index, id, object.width, object.height, object.baselineOffset, margin ) )
	group:removeSelf()
end

local nextRow = 1
local function onFrame()
	for _ = 1, PER_FRAME do
		if nextRow > #rows then
			Runtime:removeEventListener( "enterFrame", onFrame )
			file:write( ( "done\t%d\t%s\t%s\n" ):format( #rows, display.contentScaleX, display.contentScaleY ) )
			file:close()
			print( "TEXT SET DONE" )
			return
		end
		draw( rows[nextRow], nextRow )
		nextRow = nextRow + 1
	end
end
Runtime:addEventListener( "enterFrame", onFrame )
