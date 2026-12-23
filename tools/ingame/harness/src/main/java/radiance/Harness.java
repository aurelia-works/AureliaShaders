package radiance;

import net.fabricmc.api.ClientModInitializer;
import net.fabricmc.fabric.api.client.event.lifecycle.v1.ClientTickEvents;
import net.minecraft.client.MinecraftClient;
import net.minecraft.client.network.ClientPlayerEntity;
import net.minecraft.client.texture.NativeImage;
import net.minecraft.client.util.ScreenshotRecorder;
import org.lwjgl.opengl.GL33;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
import java.lang.reflect.Method;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;

/**
 * Runs scripts dropped in {@code <gameDir>/radiance/queue/*.txt}, one after another, against the open world.
 * It writes {@code radiance/out/...} and renames each finished script to {@code *.done} (or {@code *.failed}).
 * Between scripts the frame rate is capped so an idle game does not disturb other work.
 *
 * Steps, one per line ({@code #} comments):
 *   res WIDTH HEIGHT                                         framebuffer size, not the window's
 *   wait TICKS | settle TICKS | cmd COMMAND | tp X Y Z YAW PITCH | rd CHUNKS | fov DEGREES
 *   pack NAME | pack off | shot PATH | perf PATH SECONDS
 *   fly PATH SECONDS x,y,z,yaw,pitch x,y,z,yaw,pitch ...     camera path at real-time speed, measured
 *   rec DIR FRAMES FPS x,y,z,yaw,pitch ...                   the same path, one PNG per 1/FPS s of path time
 *   until planned|built | quit
 */
public final class Harness implements ClientModInitializer {
    private static final Logger LOG = LoggerFactory.getLogger("radiance");
    private static final MinecraftClient MC = MinecraftClient.getInstance();
    private static final int IDLE_FPS = 15;
    private static final int QUERIES = 16;

    private static final ExecutorService WRITER = Executors.newFixedThreadPool(3);
    private static final int MAX_PENDING_IMAGES = 12;
    private static final java.util.concurrent.Semaphore IMAGE_SLOTS = new java.util.concurrent.Semaphore(MAX_PENDING_IMAGES);

    private static Path root;
    private static Path running;
    private static List<String> steps = List.of();
    private static int next;
    private static int waitTicks;
    private static int settleNeed;
    private static int stable;
    private static int inStep;
    private static String until;
    private static double[] hold;

    // measurement
    private static String measure;
    private static long measureEnd;
    private static long measureStart;
    private static long lastFrame;
    private static int gcBefore;
    private static long[] frames = new long[1 << 17];
    private static long[] gpu = new long[1 << 17];
    private static int frameCount;
    private static int gpuCount;
    private static int[] queries;
    private static final ArrayDeque<Integer> inFlight = new ArrayDeque<>();
    private static final ArrayDeque<Integer> freeQueries = new ArrayDeque<>();
    private static int current = -1;

    // camera path
    private static double[][] path;
    private static double pathSeconds;
    private static String recordDir;
    private static int recordFrame;
    private static int recordTotal;
    private static double recordFps;
    private static String shot;
    private static int shotDelay;

    @Override
    public void onInitializeClient() {
        root = MC.runDirectory.toPath().resolve("radiance");
        ClientTickEvents.END_CLIENT_TICK.register(client -> tick());
    }

    private static void tick() {
        if (MC.world == null || MC.player == null) return;
        try {
            if (running == null) {
                poll();
                return;
            }
            step();
        } catch (Exception e) {
            LOG.error("script {} failed at step {}", running, next, e);
            finish(".failed");
        }
    }

    private static void poll() throws IOException {
        Path queue = root.resolve("queue");
        if (!Files.isDirectory(queue)) return;
        try (var files = Files.list(queue)) {
            var first = files.filter(p -> p.toString().endsWith(".txt")).sorted().findFirst();
            if (first.isEmpty()) return;
            running = first.get();
        }
        steps = Files.readAllLines(running);
        next = 0;
        waitTicks = 0;
        MC.options.getMaxFps().setValue(260);
        MC.getWindow().setFramerateLimit(260);
        MC.options.hudHidden = true;
        LOG.info("script {} ({} lines)", running.getFileName(), steps.size());
    }

    private static void finish(String suffix) {
        hold = null;
        path = null;
        measure = null;
        recordDir = null;
        until = null;
        settleNeed = 0;
        shot = null;
        if (MC.world != null) MC.getWindow().setFramerateLimit(IDLE_FPS);
        WRITER.submit(() -> { });
        try {
            IMAGE_SLOTS.acquire(MAX_PENDING_IMAGES);
            IMAGE_SLOTS.release(MAX_PENDING_IMAGES);
            Files.move(running, running.resolveSibling(running.getFileName() + suffix), StandardCopyOption.REPLACE_EXISTING);
        } catch (IOException | InterruptedException e) {
            LOG.error("could not finish {}", running, e);
        }
        LOG.info("script {} {}", running.getFileName(), suffix);
        running = null;
    }

    private static void step() throws Exception {
        inStep++;
        if (waitTicks > 0) {
            waitTicks--;
            return;
        }
        if (settleNeed > 0) {
            boolean ready = MC.worldRenderer.isTerrainRenderComplete();
            stable = ready ? stable + 1 : 0;
            if ((inStep < settleNeed || stable < 20) && inStep < 20 * 90) return;
            if (stable < 20) LOG.warn("terrain did not settle at line {}", next);
            settleNeed = 0;
        }
        if (until != null) {
            if (!reached(until)) {
                if (inStep > 20 * 600) throw new IllegalStateException("timed out: until " + until);
                return;
            }
            until = null;
        }
        if (measure != null || recordDir != null || shot != null) return;
        while (next < steps.size()) {
            String line = steps.get(next++).strip();
            if (line.isEmpty() || line.startsWith("#")) continue;
            inStep = 0;
            String[] a = line.split("\\s+");
            switch (a[0]) {
                case "wait" -> waitTicks = Integer.parseInt(a[1]);
                case "settle" -> { settleNeed = Integer.parseInt(a[1]); stable = 0; }
                case "cmd" -> MC.player.networkHandler.sendChatCommand(line.substring(4));
                case "tp" -> teleport(numbers(a, 1, 5));
                case "free" -> hold = null;
                case "rd" -> MC.options.getViewDistance().setValue(Integer.parseInt(a[1]));
                case "res" -> {
                    // Renders at any size whatever the monitor: only the last copy to the window is cropped.
                    MC.getWindow().setFramebufferWidth(Integer.parseInt(a[1]));
                    MC.getWindow().setFramebufferHeight(Integer.parseInt(a[2]));
                    MC.onResolutionChanged();
                }
                case "fov" -> MC.options.getFov().setValue(Integer.parseInt(a[1]));
                case "pack" -> { pack(line.substring(5).strip()); waitTicks = 10; }
                case "shot" -> { shotDelay = 2; shot = a[1]; }
                case "perf" -> begin(a[1], Double.parseDouble(a[2]));
                case "fly" -> {
                    path = points(a, 3);
                    pathSeconds = Double.parseDouble(a[2]);
                    begin(a[1], pathSeconds);
                }
                case "rec" -> {
                    path = points(a, 4);
                    recordTotal = Integer.parseInt(a[2]);
                    recordFps = Double.parseDouble(a[3]);
                    recordFrame = -8; // a few frames on the first pose before recording
                    recordDir = a[1];
                }
                case "until" -> until = a[1];
                case "quit" -> { finish(".done"); MC.scheduleStop(); return; }
                default -> throw new IllegalArgumentException(line);
            }
            return;
        }
        finish(".done");
    }

    // --- steps ---------------------------------------------------------------------------------

    private static double[] numbers(String[] a, int from, int count) {
        double[] v = new double[count];
        for (int i = 0; i < count; i++) v[i] = Double.parseDouble(a[from + i]);
        return v;
    }

    private static double[][] points(String[] a, int from) {
        double[][] p = new double[a.length - from][];
        for (int i = 0; i < p.length; i++) p[i] = numbers(a[from + i].split(","), 0, 5);
        return p;
    }

    private static void teleport(double[] p) {
        MC.player.networkHandler.sendChatCommand(String.format(java.util.Locale.ROOT, "tp @s %.3f %.3f %.3f %.3f %.3f", p[0], p[1], p[2], p[3], p[4]));
        hold = p;
    }

    private static void place(double[] p) {
        ClientPlayerEntity e = MC.player;
        double y = p[1];
        e.setPosition(p[0], y, p[2]);
        e.prevX = e.lastRenderX = p[0];
        e.prevY = e.lastRenderY = y;
        e.prevZ = e.lastRenderZ = p[2];
        e.setVelocity(0, 0, 0);
        e.setYaw((float) p[3]);
        e.prevYaw = (float) p[3];
        e.setPitch((float) p[4]);
        e.prevPitch = (float) p[4];
        e.headYaw = e.prevHeadYaw = (float) p[3];
    }

    /** Catmull-Rom through the points, t in 0..1. */
    private static double[] along(double t) {
        int n = path.length - 1;
        if (n == 0) return path[0];
        double s = Math.min(Math.max(t, 0), 0.999999) * n;
        int i = (int) s;
        double f = s - i;
        double[] a = path[Math.max(i - 1, 0)], b = path[i], c = path[i + 1], d = path[Math.min(i + 2, n)];
        double[] out = new double[5];
        for (int k = 0; k < 5; k++) {
            out[k] = 0.5 * (2 * b[k] + (c[k] - a[k]) * f + (2 * a[k] - 5 * b[k] + 4 * c[k] - d[k]) * f * f
                    + (3 * b[k] - a[k] - 3 * c[k] + d[k]) * f * f * f);
        }
        return out;
    }

    /** Iris has no public call to choose a pack, so this uses its config the way its own screen does. */
    private static void pack(String name) throws Exception {
        Class<?> iris;
        try {
            iris = Class.forName("net.irisshaders.iris.Iris");
        } catch (ClassNotFoundException e) {
            iris = Class.forName("net.coderbot.iris.Iris");
        }
        Object config = iris.getMethod("getIrisConfig").invoke(null);
        boolean on = !name.equals("off");
        if (on) config.getClass().getMethod("setShaderPackName", String.class).invoke(config, name);
        config.getClass().getMethod("setShadersEnabled", boolean.class).invoke(config, on);
        config.getClass().getMethod("save").invoke(config);
        long t = System.nanoTime();
        iris.getMethod("reload").invoke(null);
        LOG.info("pack {} loaded in {} ms", name, (System.nanoTime() - t) / 1_000_000);
    }

    private static boolean reached(String what) throws Exception {
        Class<?> sessions = Class.forName("com.aureliatransit.architecture.station.world.StationSessions");
        Method m = sessions.getDeclaredMethod(what.equals("built") ? "built" : "pending", UUID.class);
        m.setAccessible(true);
        return m.invoke(null, MC.player.getUuid()) != null;
    }

    // --- frames --------------------------------------------------------------------------------

    private static int collections() {
        int n = 0;
        for (var gc : java.lang.management.ManagementFactory.getGarbageCollectorMXBeans()) n += (int) gc.getCollectionCount();
        return n;
    }

    private static void begin(String name, double seconds) {
        if (queries == null) {
            queries = new int[QUERIES * 2];
            GL33.glGenQueries(queries);
        }
        inFlight.clear();
        freeQueries.clear();
        for (int i = 0; i < QUERIES; i++) freeQueries.add(i);
        frameCount = gpuCount = 0;
        lastFrame = 0;
        gcBefore = collections();
        measureStart = System.nanoTime();
        measureEnd = measureStart + (long) (seconds * 1e9);
        measure = name;
    }

    /** Before the frame's first GL command. */
    public static void frameStart() {
        if (MC.world == null || MC.player == null) return;
        long now = System.nanoTime();
        if (recordDir != null) {
            place(along(Math.max(recordFrame, 0) / (double) Math.max(recordTotal - 1, 1)));
        } else if (path != null && measure != null) {
            place(along((now - measureStart) / 1e9 / pathSeconds));
        } else if (hold != null) {
            place(hold);
        }
        if (measure == null) return;
        if (lastFrame != 0 && frameCount < frames.length) frames[frameCount++] = now - lastFrame;
        lastFrame = now;
        Integer q = freeQueries.poll();
        if (q != null) {
            GL33.glQueryCounter(queries[q * 2], GL33.GL_TIMESTAMP);
            current = q;
        }
    }

    /** After the frame's last GL command, before the swap. */
    public static void frameEnd() {
        try {
            if (measure != null) {
                if (current >= 0) {
                    GL33.glQueryCounter(queries[current * 2 + 1], GL33.GL_TIMESTAMP);
                    inFlight.add(current);
                    current = -1;
                }
                while (!inFlight.isEmpty() && GL33.glGetQueryObjecti(queries[inFlight.peek() * 2 + 1], GL33.GL_QUERY_RESULT_AVAILABLE) != 0) {
                    int q = inFlight.poll();
                    long span = GL33.glGetQueryObjecti64(queries[q * 2 + 1], GL33.GL_QUERY_RESULT) - GL33.glGetQueryObjecti64(queries[q * 2], GL33.GL_QUERY_RESULT);
                    if (gpuCount < gpu.length) gpu[gpuCount++] = span;
                    freeQueries.add(q);
                }
                if (System.nanoTime() >= measureEnd) {
                    write(measure);
                    measure = null;
                    if (path != null) { hold = path[path.length - 1]; path = null; }
                }
            } else if (recordDir != null) {
                if (recordFrame >= 0) save(recordDir + String.format("/%04d.png", recordFrame));
                recordFrame++;
                long pace = (long) (1e9 / recordFps);
                while (System.nanoTime() - lastRecord < pace) Thread.onSpinWait();
                lastRecord = System.nanoTime();
                if (recordFrame >= recordTotal) {
                    hold = path[path.length - 1];
                    path = null;
                    recordDir = null;
                }
            } else if (shot != null && shotDelay-- <= 0) {
                save(shot + ".png");
                shot = null;
            }
        } catch (IOException e) {
            throw new java.io.UncheckedIOException(e);
        }
    }

    private static long lastRecord;

    private static void save(String name) throws IOException {
        Path file = root.resolve("out").resolve(name);
        Files.createDirectories(file.getParent());
        IMAGE_SLOTS.acquireUninterruptibly();
        NativeImage image = ScreenshotRecorder.takeScreenshot(MC.getFramebuffer());
        WRITER.submit(() -> {
            try (image) {
                image.writeTo(file);
            } catch (IOException e) {
                LOG.error("could not write {}", file, e);
            } finally {
                IMAGE_SLOTS.release();
            }
        });
    }

    private static void write(String name) throws IOException {
        Path file = root.resolve("out").resolve(name + ".json");
        Files.createDirectories(file.getParent());
        Runtime r = Runtime.getRuntime();
        String json = "{\"seconds\":" + (System.nanoTime() - measureStart) / 1e9
                + ",\"width\":" + MC.getFramebuffer().textureWidth + ",\"height\":" + MC.getFramebuffer().textureHeight
                + ",\"collections\":" + (collections() - gcBefore)
                + ",\"heapMiB\":" + ((r.totalMemory() - r.freeMemory()) >> 20)
                + ",\"frameNs\":" + Arrays.toString(Arrays.copyOf(frames, frameCount))
                + ",\"gpuNs\":" + Arrays.toString(Arrays.copyOf(gpu, gpuCount)) + "}";
        Files.writeString(file, json);
    }
}
