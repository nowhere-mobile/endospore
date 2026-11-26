package android.content;

/** Test stand-in: the application context and the one system service RelayConnectionService asks for. */
public class Context {
    public static Object telecom;
    public Context getApplicationContext() { return this; }
    public <T> T getSystemService(Class<T> c) { return c.isInstance(telecom) ? c.cast(telecom) : null; }
}
