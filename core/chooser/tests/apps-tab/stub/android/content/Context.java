// NWP-20261229-01 (RF-002): the one android type the lifted relayYourApps names; RelayCases' re-lay reads no file.
package android.content;

public class Context {
    public java.io.File getFilesDir() { return new java.io.File("."); }
}
