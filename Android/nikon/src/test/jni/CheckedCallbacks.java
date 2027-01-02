/** SIMULATED cache listener running against the Swift callbacks with JVM JNI checks enabled. */
public final class CheckedCallbacks {
    private int chunks;
    private int failures;
    private int events;
    private native boolean exercise();

    public boolean chunk(long offset, byte[] payload) {
        if (payload.length != 2 || payload[0] != 42 || payload[1] != 7) throw new AssertionError();
        chunks++;
        if (offset == 0) throw new IllegalStateException("cache write failed");
        return offset == 2;
    }

    public void event(int code, long transaction, long[] parameters) {
        if (code != 0x4002 || transaction != 7 || parameters[0] != 42) throw new AssertionError();
        events++;
        throw new IllegalStateException("event callback failed");
    }

    public void failed(String reason) {
        if (!"rejected".equals(reason)) throw new AssertionError();
        failures++;
        throw new IllegalStateException("terminal callback failed");
    }

    public static void main(String[] args) {
        System.load(args[0]);
        CheckedCallbacks listener = new CheckedCallbacks();
        if (!listener.exercise() || listener.chunks != 3 || listener.failures != 2 || listener.events != 1) {
            throw new AssertionError("incorrect acceptance or leaked JNI exception");
        }
    }
}
