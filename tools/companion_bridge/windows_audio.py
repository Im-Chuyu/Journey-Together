"""Read the mute state of Windows' default microphone without opening it."""
import ctypes
import os
import uuid


def _guid(text):
    return (ctypes.c_ubyte * 16).from_buffer_copy(uuid.UUID(text).bytes_le)


def _call(obj, index, argtypes=(), *args):
    pointer = ctypes.c_void_p
    vtable = ctypes.cast(obj, ctypes.POINTER(ctypes.POINTER(pointer))).contents
    call = ctypes.WINFUNCTYPE(ctypes.c_long, pointer, *argtypes)(vtable[index])
    return call(obj, *args)


def default_microphone_muted():
    if os.name != "nt":
        return False
    pointer = ctypes.c_void_p
    byref = ctypes.byref
    ole = ctypes.windll.ole32
    initialized = ole.CoInitialize(None)
    if initialized < 0:
        return False
    enumerator, device, volume = pointer(), pointer(), pointer()
    try:
        clsid = _guid("BCDE0395-E52F-467C-8E3D-C4579291692E")
        iid = _guid("A95664D2-9614-4F35-A746-DE8DB63617E6")
        if ole.CoCreateInstance(byref(clsid), None, 23, byref(iid), byref(enumerator)) < 0:
            return False
        # The two recognition engines can use different Windows audio roles.
        # Report a definite mute only when all default capture roles are muted.
        for role in (0, 1, 2):
            # IMMDeviceEnumerator::GetDefaultAudioEndpoint(eCapture, role)
            if _call(enumerator, 4, (ctypes.c_int, ctypes.c_int, ctypes.POINTER(pointer)),
                     1, role, byref(device)) < 0:
                return False
            endpoint_volume = _guid("5CDF2C82-841E-4546-9722-0CF74078229A")
            # IMMDevice::Activate(IAudioEndpointVolume)
            if _call(device, 3, (pointer, ctypes.c_ulong, pointer, ctypes.POINTER(pointer)),
                     byref(endpoint_volume), 23, None, byref(volume)) < 0:
                return False
            muted = ctypes.c_int()
            # IAudioEndpointVolume::GetMute
            if _call(volume, 15, (ctypes.POINTER(ctypes.c_int),), byref(muted)) < 0 or not muted.value:
                return False
            _call(volume, 2)
            _call(device, 2)
            volume, device = pointer(), pointer()
        return True
    except OSError:
        return False
    finally:
        for obj in (volume, device, enumerator):
            if obj:
                _call(obj, 2)
        ole.CoUninitialize()
