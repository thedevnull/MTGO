# Bug report for bugs.winehq.org

Suggested fields:

- **Product:** Wine
- **Component:** winmm (the bug also involves `resampledmo`; mention it in the text)
- **Version:** 11.23
- **Hardware / OS:** x86-64 / Linux
- **Keywords:** download (if you attach the installer link)

---

**Summary:**

Magic: The Gathering Online has no sound (waveOutGetVolume() with a device ID, IWMResamplerProps::SetHalfFilterLength() returns E_NOTIMPL)

**Description:**

Magic: The Gathering Online (MTGO, .NET Framework 4.8 / WPF, ClickOnce installer:
https://mtgo.patch.daybreakgames.com/patch/mtg/live/client/setup.exe) runs, but
it plays no sound at all. Wine's own audio test (winecfg) works on the same
system, and the PulseAudio/PipeWire streams created by the game are not muted
and are at 100% volume. The game does write audio to the streams, but the
samples are silent.

MTGO plays sound through NAudio 2.1 (NAudio.WinMM + NAudio.Wasapi). I found two
separate causes in Wine. Each one is enough on its own to silence the game.

**1. waveOutGetVolume() rejects a device identifier (dlls/winmm/waveform.c)**

MTGO calls `waveOutGetVolume(0, &vol)`: it passes a device ID (0) instead of an
open HWAVEOUT and does not check the return value. On Windows, the `hwo`
parameter can also be a device identifier, and since Vista the call returns the
application's session volume. Wine looks the value up as a handle, fails with
MMSYSERR_INVALHANDLE and leaves `*vol` unchanged. The game then sees a volume of
0 and mixes everything to silence.

Relevant trace (+winmm), before any fix:

    trace:winmm:waveOutGetVolume (0000000000000000, 0000009029E5DC80)

(returns MMSYSERR_INVALHANDLE; the output is never written)

waveOutSetVolume() has the same problem.

**2. IWMResamplerProps::SetHalfFilterLength() returns E_NOTIMPL (dlls/resampledmo/resampler.c)**

NAudio's MediaFoundationResampler creates CLSID_CResamplerMediaObject, calls
IMFTransform::SetInputType() and SetOutputType(), then calls
`IWMResamplerProps::SetHalfFilterLength(60)`. The NAudio interop declaration
turns any failing HRESULT into an exception, so E_NOTIMPL aborts the resampler
setup. MTGO catches the exception and keeps sending silence to the
already-open waveOut devices. ProcessMessage/ProcessInput/ProcessOutput are
never called.

Relevant trace (+dmo):

    trace:dmo:resampler_factory_CreateInstance Created resampler ...
    trace:dmo:transform_SetInputType iface ..., id 0, type ..., flags 0.
    trace:dmo:transform_SetOutputType iface ..., id 0, type ..., flags 0.
    fixme:dmo:resampler_props_SetHalfFilterLength iface ..., count 60 stub!
    (no further calls on the transform)

According to the documentation, valid values are 1 to 128. Returning S_OK for
that range, and E_INVALIDARG outside it, is enough for MTGO.

**Result:** with both issues worked around in a local build, MTGO plays sound
normally. With only one of them fixed, it is still silent.

**Steps to reproduce:**

1. Create a clean 64-bit prefix and run `winetricks -q corefonts dotnet48`
   (the renderer=gdi tweak avoids a black window but does not affect audio).
2. Run setup.exe from the link above, install and log in.
3. Interact with the UI or start a game: no sound.
4. `WINEDEBUG=+winmm,+dmo` shows the traces above.

**Note:** I used an AI assistant (Claude) to help analyze the traces and find
these two causes. I am not submitting AI-written code, only this analysis.
Earlier community analysis of the same symptom:
https://github.com/pauleve/docker-mtgo/issues/217
