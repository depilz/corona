package plugin.throwtest;

import com.naef.jnlua.JavaFunction;
import com.naef.jnlua.LuaState;
import com.naef.jnlua.NamedJavaFunction;

/** Test plugin: throwtest.throwNow( message ) throws a Java exception with that message. */
public class LuaLoader implements JavaFunction {
	private static class ThrowNow implements NamedJavaFunction {
		@Override
		public String getName() {
			return "throwNow";
		}

		@Override
		public int invoke(LuaState L) {
			throw new IllegalStateException(L.checkString(1));
		}
	}

	@Override
	public int invoke(LuaState L) {
		L.register(L.toString(1), new NamedJavaFunction[] { new ThrowNow() });
		return 1;
	}
}
