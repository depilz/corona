------------------------------------------------------------------------------
--
-- This file is part of the Corona game engine.
-- For overview and more information on licensing please refer to README.md 
-- Home page: https://github.com/coronalabs/corona
-- Contact: support@coronalabs.com
--
------------------------------------------------------------------------------

-- Platform dependent initialization for iOS template

local params = ...

local overlay = params.overlay
local onShellComplete = params.onShellComplete
local onShellCompleteCalled = false

-- Arrange to call onShellComplete() only once
local function callOnShellComplete(param)
	if not onShellCompleteCalled then
		onShellCompleteCalled = true
		onShellComplete(param)
	end
end

function overlay:setStatusBarMode( mode )
--	print( "WARNING: setStatusBarMode is not supported in Linux Simulator" )
end

-------------------------------------------------------------------------------
-- Splash screen validation for Enterprise
-------------------------------------------------------------------------------
-- local fileExists, coronaSetup = pcall(require, '_CoronaSetup')
-- if fileExists then
-- 	coronaSetup.validateSplashScreen()
-- end

-- Tell the runtime that shell.lua has completed
callOnShellComplete(nil)
