package android.os;
public class PowerManager { final boolean on; public PowerManager(boolean on) { this.on = on; } public boolean isInteractive() { return on; } }
