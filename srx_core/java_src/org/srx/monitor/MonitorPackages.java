package org.srx.monitor;

import android.os.DeadObjectException;
import android.os.IBinder;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;

// Resolves UIDs through IPackageManager and reconnects after system_server restarts.
public final class MonitorPackages {
  private final Method getService;
  private final Method asInterface;
  private final Method getPackagesForUid;
  private final Method getNameForUid;
  private volatile Object packageManager;

  public MonitorPackages() throws ReflectiveOperationException {
    Class<?> api = Class.forName("android.content.pm.IPackageManager");
    Class<?> stub = Class.forName("android.content.pm.IPackageManager$Stub");
    getService = Class.forName("android.os.ServiceManager").getMethod("getService", String.class);
    asInterface = stub.getMethod("asInterface", IBinder.class);
    getPackagesForUid = api.getMethod("getPackagesForUid", int.class);
    getNameForUid = api.getMethod("getNameForUid", int.class);
  }

  public String[] packagesForUid(int uid) {
    return (String[]) invokeUidQuery(getPackagesForUid, uid, "read UID packages");
  }

  public String sharedName(int uid) {
    return (String) invokeUidQuery(getNameForUid, uid, "read shared UID");
  }

  private Object invokeUidQuery(Method method, int uid, String action) {
    Object current = null;
    try {
      current = currentPackageManager(null);
      return method.invoke(current, uid);
    } catch (InvocationTargetException error) {
      if (current == null || !isDeadObject(error)) {
        throw new IllegalStateException(action, error);
      }
      return retryUidQuery(method, uid, action, current);
    } catch (ReflectiveOperationException error) {
      throw new IllegalStateException(action, error);
    }
  }

  private Object retryUidQuery(Method method, int uid, String action, Object stale) {
    Object refreshed = null;
    try {
      refreshed = currentPackageManager(stale);
      return method.invoke(refreshed, uid);
    } catch (InvocationTargetException error) {
      if (refreshed != null && isDeadObject(error)) {
        clearPackageManager(refreshed);
      }
      throw new IllegalStateException(action, error);
    } catch (ReflectiveOperationException error) {
      throw new IllegalStateException(action, error);
    }
  }

  private Object currentPackageManager(Object stale) throws ReflectiveOperationException {
    Object cached = packageManager;
    if (cached != null && cached != stale) {
      return cached;
    }
    synchronized (this) {
      if (packageManager != null && packageManager != stale) {
        return packageManager;
      }
      IBinder binder = (IBinder) getService.invoke(null, "package");
      if (binder == null) {
        packageManager = null;
        throw new IllegalStateException("package service is unavailable");
      }
      Object fresh = asInterface.invoke(null, binder);
      if (fresh == null) {
        packageManager = null;
        throw new IllegalStateException("package manager is unavailable");
      }
      packageManager = fresh;
      return fresh;
    }
  }

  private synchronized void clearPackageManager(Object stale) {
    if (packageManager == stale) {
      packageManager = null;
    }
  }

  private static boolean isDeadObject(Throwable error) {
    for (Throwable cause = error; cause != null; cause = cause.getCause()) {
      if (cause instanceof DeadObjectException) {
        return true;
      }
    }
    return false;
  }
}
