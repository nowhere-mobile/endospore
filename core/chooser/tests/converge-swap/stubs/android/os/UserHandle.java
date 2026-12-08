package android.os;
public class UserHandle { public final int id; UserHandle(int i) { id = i; } public static UserHandle of(int i) { return new UserHandle(i); } }
