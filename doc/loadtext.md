# loadtext

`loadtext` compiles a string of Lua source, as `loadstring` does, and refuses precompiled Lua (bytecode).

```lua
local chunk, message = loadtext( source [, chunkname] )
```

`loadstring` accepts both. Use `loadtext` for code that should only ever be source.

## Arguments and results

- `source` (string): the Lua source.
- `chunkname` (string, optional): the name used in error messages. The default is the source itself.

It returns the compiled function, without running it. When it cannot, it returns `nil` and a message:

- for a syntax error, the same message as `loadstring`;
- for a source whose first byte is 27, the byte every precompiled chunk starts with: `attempt to load a binary chunk`.
  Nothing is compiled.

An empty source is an empty chunk. An argument of the wrong type raises an error, as in `loadstring`.

## Example

```lua
local chunk, message = loadtext( "return 6 * 7", "=answer" )
if chunk then
    print( chunk() )  --> 42
else
    print( "Could not load: " .. message )
end
```

## Older engines

An engine without this function has no global `loadtext`, so code that must run there too can check for it:

```lua
if loadtext then
    -- it can refuse precompiled Lua
end
```

## It is not a sandbox

`loadtext` only decides what gets compiled. The loaded code runs like any other code of the app: it sees every global,
`loadstring` included, and can load precompiled Lua through it. To limit the globals it sees, give it its own
environment with `setfenv` before calling it. Never run code you do not trust.

`load`, `loadstring`, `loadfile`, `dofile` and `require` work as before.
