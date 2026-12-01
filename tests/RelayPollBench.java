import java.lang.management.ManagementFactory;
import java.nio.file.Files;
import java.nio.file.Path;
import com.sun.management.ThreadMXBean;
import se.krka.kahlua.j2se.J2SEPlatform;
import se.krka.kahlua.luaj.compiler.LuaCompiler;
import se.krka.kahlua.vm.JavaFunction;
import se.krka.kahlua.vm.KahluaTable;
import se.krka.kahlua.vm.KahluaThread;

public final class RelayPollBench {
    public static void main(String[] args) throws Exception {
        Path modules = Path.of(args[0]);
        var platform = J2SEPlatform.getInstance();
        var env = platform.newEnvironment();
        var vm = new KahluaThread(System.out, platform, env);
        vm.debugOwnerThread = Thread.currentThread();
        KahluaTable loaded = platform.newTable();
        env.rawset("require", (JavaFunction) (frame, count) -> {
            String module = (String) frame.get(0);
            if (loaded.rawget(module) == null) {
                try {
                    String lua = Files.readString(modules.resolve(module + ".lua"));
                    loaded.rawset(module, vm.call(LuaCompiler.loadstring(lua, module, env), new Object[0]));
                } catch (java.io.IOException e) { throw new IllegalStateException(e); }
            }
            return frame.push(loaded.rawget(module));
        });
        var bean = ManagementFactory.getPlatformMXBean(ThreadMXBean.class);
        bean.setThreadAllocatedMemoryEnabled(true);
        env.rawset("allocated", (JavaFunction) (frame, count) -> frame.push((double) bean.getCurrentThreadAllocatedBytes()));
        env.rawset("clock", (JavaFunction) (frame, count) -> frame.push(System.nanoTime() / 1e9));
        var options = platform.newTable();
        options.rawset(1, args[2]);
        options.rawset(2, args.length > 3 ? args[3] : "1");
        env.rawset("ARGS", options);
        vm.call(LuaCompiler.loadstring(Files.readString(Path.of(args[1])), args[1], env), new Object[0]);
    }
}
