ExternalProject_Add(luajit
    GIT_REPOSITORY https://github.com/LuaJIT/LuaJIT.git
    GIT_TAG @LUAJIT_REF@
    SOURCE_DIR ${SOURCE_LOCATION}
    UPDATE_COMMAND ""
    CONFIGURE_COMMAND sed -i "/^Libs\\.private/d" <SOURCE_DIR>/etc/luajit.pc
    BUILD_COMMAND ${EXEC} LTO=0 make -C <SOURCE_DIR>
        TARGET_SYS=Windows
        HOST_CC=cc
        CROSS=${CMAKE_INSTALL_PREFIX}/bin/${TARGET_ARCH}-
        BUILDMODE=static
        XCFLAGS=-DLUAJIT_ENABLE_LUA52COMPAT
        FILE_T=luajit.exe
        amalg
    INSTALL_COMMAND ${EXEC} LTO=0 make -C <SOURCE_DIR>
        TARGET_SYS=Windows
        HOST_CC=cc
        CROSS=${CMAKE_INSTALL_PREFIX}/bin/${TARGET_ARCH}-
        BUILDMODE=static
        XCFLAGS=-DLUAJIT_ENABLE_LUA52COMPAT
        FILE_T=luajit.exe
        INSTALL_DEP=src/luajit.exe
        PREFIX=${MINGW_INSTALL_PREFIX}
        install
    LOG_DOWNLOAD 1 LOG_UPDATE 1 LOG_CONFIGURE 1 LOG_BUILD 1 LOG_INSTALL 1
)
