# Windows mpv build for 67 Cinema

The workflow builds mpv as a separate Windows x64 executable with LuaJIT enabled for the playback gesture script. It records the binaries' SHA-256, their imported DLL names, the exact input revisions and license texts. Keep the resulting corresponding-source archive alongside the Windows installer whenever distributing this build.

The Windows workflow and overlay are adapted from [immuch360/libmpv-builds at c8812d7](https://github.com/immuch360/libmpv-builds/tree/c8812d7a8d8732f5d1f77ee3cad5877e308476fd). The base recipe is [Predidit/libmpv-win32-video-cmake at fdf7512](https://github.com/Predidit/libmpv-win32-video-cmake/tree/fdf75129fc694b5ca555ce73cffc43bb6943ae13). The toolchain source revisions for LLVM, mingw-w64 and C++/WinRT are recorded in the included `builds/windows/sources.lock` at those upstream repositories. The workflow pins the build container by digest.

The two integration files register the pinned LuaJIT source in the upstream recipe. The build otherwise uses upstream mpv and does not ship an extra DirectX compiler DLL. 67 Cinema's MIT license covers its own code. The player and its dependencies keep their own licenses, included beside the binary.

See [.github/workflows/mpv.yml](../../.github/workflows/mpv.yml) for the build procedure. The recipe and complete library source snapshots used by that build are packaged before compilation. Use `SOURCES.txt` to match the build inputs to `BUILDINFO.txt` and the SHA-256 results.

The pinned mpv commit's committer time supplies `SOURCE_DATE_EPOCH` to the compiler and PE linker. The build records this value in `BUILDINFO.txt` and omits PDB references from the release player. To verify the player, dispatch two separate runs of the same recipe revision with `independent_rebuild` enabled. Run [Compare independent mpv builds](../../.github/workflows/mpv-reproducibility.yml) with both run IDs. It checks the recorded dependencies and the original bytes of both Windows executables.
