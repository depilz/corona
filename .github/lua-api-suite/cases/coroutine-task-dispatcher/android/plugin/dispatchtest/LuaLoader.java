package plugin.dispatchtest;

import com.ansca.corona.CoronaLua;
import com.ansca.corona.CoronaRuntime;
import com.ansca.corona.CoronaRuntimeTask;
import com.ansca.corona.CoronaRuntimeTaskDispatcher;
import com.naef.jnlua.JavaFunction;
import com.naef.jnlua.LuaState;
import com.naef.jnlua.LuaType;
import com.naef.jnlua.NamedJavaFunction;

/** Test plugin: dispatchtest.send( listener ) calls that function from a task sent through a task dispatcher. */
public class LuaLoader implements JavaFunction {
	private static class Send implements NamedJavaFunction {
		@Override
		public String getName() {
			return "send";
		}

		@Override
		public int invoke(LuaState L) {
			L.checkType(1, LuaType.FUNCTION);
			final int listener = CoronaLua.newRef(L, 1);
			new CoronaRuntimeTaskDispatcher(L).send(new CoronaRuntimeTask() {
				@Override
				public void executeUsing(CoronaRuntime runtime) {
					LuaState L = runtime.getLuaState();
					L.rawGet(LuaState.REGISTRYINDEX, listener);
					CoronaLua.deleteRef(L, listener);
					L.call(0, 0);
				}
			});
			return 0;
		}
	}

	@Override
	public int invoke(LuaState L) {
		L.register(L.toString(1), new NamedJavaFunction[] { new Send() });
		return 1;
	}
}
