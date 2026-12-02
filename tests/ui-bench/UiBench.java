import com.sun.management.ThreadMXBean;
import java.lang.management.ManagementFactory;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.Map;
import java.util.Set;
import se.krka.kahlua.j2se.J2SEPlatform;
import se.krka.kahlua.luaj.compiler.LuaCompiler;
import se.krka.kahlua.vm.JavaFunction;
import se.krka.kahlua.vm.KahluaTable;
import se.krka.kahlua.vm.KahluaThread;

public final class UiBench {
    final J2SEPlatform platform = J2SEPlatform.getInstance();
    final KahluaTable env = platform.newEnvironment();
    final KahluaThread vm = new KahluaThread(System.out, platform, env);
    final Map<String, Path> modules = new java.util.TreeMap<>();
    final Map<String, Object> loaded = new HashMap<>();
    final Set<String> game = Set.of("Chat/ISChat", "ISUI/ISPanel", "ISUI/ISTextEntryBox", "ISUI/ISCollapsableWindow");

    Object run(Path path) throws Exception {
        return vm.call(LuaCompiler.loadstring(Files.readString(path), path.toString(), env), new Object[0]);
    }

    Object require(String name) {
        if (game.contains(name)) return true;
        if (!modules.containsKey(name)) throw new IllegalArgumentException("Unknown module " + name);
        if (!loaded.containsKey(name)) {
            try {
                Object result = run(modules.get(name));
                loaded.put(name, result == null ? Boolean.TRUE : result);
            } catch (Exception e) {
                throw new IllegalStateException("Loading " + name, e);
            }
        }
        return loaded.get(name);
    }

    void bench(Path suite, Path mod, String size, String workload) throws Exception {
        vm.debugOwnerThread = Thread.currentThread();
        Path client = mod.resolve("42/media/lua/client");
        try (var paths = Files.walk(mod)) {
            for (Path path : paths.filter(p -> p.toString().endsWith(".lua")).toList()) {
                String name = client.relativize(path).toString().replaceFirst("\\.lua$", "");
                modules.put(name, path);
            }
        }
        env.rawset("require", (JavaFunction) (f, n) -> f.push(require((String) f.get(0))));
        var bean = ManagementFactory.getPlatformMXBean(ThreadMXBean.class);
        bean.setThreadCpuTimeEnabled(true);
        bean.setThreadAllocatedMemoryEnabled(true);
        env.rawset("cpu", (JavaFunction) (f, n) -> f.push((double) bean.getCurrentThreadCpuTime()));
        env.rawset("wall", (JavaFunction) (f, n) -> f.push((double) System.nanoTime()));
        env.rawset("bytes", (JavaFunction) (f, n) -> f.push((double) bean.getCurrentThreadAllocatedBytes()));
        env.rawset("SIZE", size);
        // The game's own Lua, for workloads that must time vanilla's code: path relative to media/lua.
        String gameDir = System.getenv("PZ_GAME_DIR");
        env.rawset("readGame", (JavaFunction) (f, n) -> {
            try {
                f.push(Files.readString(Path.of(gameDir, "media/lua", (String) f.get(0))));
            } catch (Exception e) {
                throw new IllegalStateException(e);
            }
            return 1;
        });
        // The string methods the game's Java-backed strings have (split takes a regex).
        KahluaTable string = (KahluaTable) env.rawget("string");
        string.rawset("split", (JavaFunction) (f, n) -> {
            KahluaTable out = platform.newTable();
            String[] parts = ((String) f.get(0)).split((String) f.get(1));
            for (int i = 0; i < parts.length; i++) out.rawset((double) (i + 1), parts[i]);
            f.push(out);
            return 1;
        });
        string.rawset("trim", (JavaFunction) (f, n) -> f.push(((String) f.get(0)).trim()));
        string.rawset("contains", (JavaFunction) (f, n) -> f.push(((String) f.get(0)).contains((String) f.get(1))));
        if (!workload.startsWith("history")) {
            run(suite.resolve("host.lua"));
            require("BetterChatUI");
            for (String name : modules.keySet()) require(name);
            System.out.println("LOADED " + loaded.size() + " " + loaded.keySet());
        }
        run(suite.resolve(workload));
    }

    public static void main(String[] args) throws Exception {
        System.out.println("VM " + KahluaThread.class.getProtectionDomain().getCodeSource().getLocation()
                + " Java " + System.getProperty("java.version"));
        new UiBench().bench(
                Path.of(args[0]), Path.of(args[1]), args[2], args.length > 3 ? args[3] : "workload.lua");
    }
}
