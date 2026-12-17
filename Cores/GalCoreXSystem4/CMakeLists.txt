cmake_minimum_required(VERSION 3.16)
project(GalCoreXSystem4 LANGUAGES C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_C_VISIBILITY_PRESET hidden)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

set(GAL_SYSROOT "" CACHE PATH "Path to prebuilt iOS dependency sysroot")
set(GAL_COREABI_INCLUDE "" CACHE PATH "Path to CoreABI include dir")
set(XSYS4_SRC_DIR "" CACHE PATH "Path to upstream xsystem4 source")
set(LIBSYS4_SRC_DIR "" CACHE PATH "Path to upstream libsys4 source")

if(NOT XSYS4_SRC_DIR OR NOT LIBSYS4_SRC_DIR)
    message(FATAL_ERROR "XSYS4_SRC_DIR and LIBSYS4_SRC_DIR must be specified")
endif()

find_program(FLEX_EXECUTABLE flex REQUIRED)
find_program(BISON_EXECUTABLE bison REQUIRED)

set(LIBSYS4_GEN_DIR "${CMAKE_CURRENT_BINARY_DIR}/libsys4_gen")
file(MAKE_DIRECTORY "${LIBSYS4_GEN_DIR}")

add_custom_command(
    OUTPUT "${LIBSYS4_GEN_DIR}/ini_parser.tab.c" "${LIBSYS4_GEN_DIR}/ini_parser.tab.h"
    COMMAND ${BISON_EXECUTABLE}
        --verbose
        "${LIBSYS4_SRC_DIR}/src/ini_parser.y"
        "--defines=${LIBSYS4_GEN_DIR}/ini_parser.tab.h"
        "--output=${LIBSYS4_GEN_DIR}/ini_parser.tab.c"
    DEPENDS "${LIBSYS4_SRC_DIR}/src/ini_parser.y"
    COMMENT "Generating libsys4 ini_parser via bison"
)

add_custom_command(
    OUTPUT "${LIBSYS4_GEN_DIR}/ini_lexer.yy.c"
    COMMAND ${FLEX_EXECUTABLE}
        -o "${LIBSYS4_GEN_DIR}/ini_lexer.yy.c"
        "${LIBSYS4_SRC_DIR}/src/ini_lexer.l"
    DEPENDS "${LIBSYS4_SRC_DIR}/src/ini_lexer.l" "${LIBSYS4_GEN_DIR}/ini_parser.tab.h"
    COMMENT "Generating libsys4 ini_lexer via flex"
)

set(LIBSYS4_SOURCES
    ${LIBSYS4_SRC_DIR}/src/aar.c
    ${LIBSYS4_SRC_DIR}/src/acx.c
    ${LIBSYS4_SRC_DIR}/src/afa.c
    ${LIBSYS4_SRC_DIR}/src/afa3.c
    ${LIBSYS4_SRC_DIR}/src/ain.c
    ${LIBSYS4_SRC_DIR}/src/ajp.c
    ${LIBSYS4_SRC_DIR}/src/ald.c
    ${LIBSYS4_SRC_DIR}/src/alk.c
    ${LIBSYS4_SRC_DIR}/src/archive.c
    ${LIBSYS4_SRC_DIR}/src/buffer.c
    ${LIBSYS4_SRC_DIR}/src/cg.c
    ${LIBSYS4_SRC_DIR}/src/dasm.c
    ${LIBSYS4_SRC_DIR}/src/dcf.c
    ${LIBSYS4_SRC_DIR}/src/dlf.c
    ${LIBSYS4_SRC_DIR}/src/ex.c
    ${LIBSYS4_SRC_DIR}/src/file.c
    ${LIBSYS4_SRC_DIR}/src/flat.c
    ${LIBSYS4_SRC_DIR}/src/fnl.c
    ${LIBSYS4_SRC_DIR}/src/hashtable.c
    ${LIBSYS4_SRC_DIR}/src/ini.c
    ${LIBSYS4_SRC_DIR}/src/instructions.c
    ${LIBSYS4_SRC_DIR}/src/jpeg.c
    ${LIBSYS4_SRC_DIR}/src/mt19937int.c
    ${LIBSYS4_SRC_DIR}/src/pcf.c
    ${LIBSYS4_SRC_DIR}/src/pms.c
    ${LIBSYS4_SRC_DIR}/src/png.c
    ${LIBSYS4_SRC_DIR}/src/qnt.c
    ${LIBSYS4_SRC_DIR}/src/rou.c
    ${LIBSYS4_SRC_DIR}/src/savefile.c
    ${LIBSYS4_SRC_DIR}/src/string.c
    ${LIBSYS4_SRC_DIR}/src/system.c
    ${LIBSYS4_SRC_DIR}/src/utfsjis.c
    ${LIBSYS4_SRC_DIR}/src/webp.c
    ${LIBSYS4_SRC_DIR}/src/zlib.c
    "${LIBSYS4_GEN_DIR}/ini_parser.tab.c"
    "${LIBSYS4_GEN_DIR}/ini_lexer.yy.c"
)

set(XSYS4_SOURCES
    ${XSYS4_SRC_DIR}/src/audio.c
    ${XSYS4_SRC_DIR}/src/audio_meta.c
    ${XSYS4_SRC_DIR}/src/audio_mixer.c
    ${XSYS4_SRC_DIR}/src/asset_manager.c
    ${XSYS4_SRC_DIR}/src/base64.c
    ${XSYS4_SRC_DIR}/src/cJSON.c
    ${XSYS4_SRC_DIR}/src/draw.c
    ${XSYS4_SRC_DIR}/src/effect.c
    ${XSYS4_SRC_DIR}/src/ffi.c
    ${XSYS4_SRC_DIR}/src/font_freetype.c
    ${XSYS4_SRC_DIR}/src/font_fnl.c
    ${XSYS4_SRC_DIR}/src/format.c
    ${XSYS4_SRC_DIR}/src/gal_embedded_shaders.c
    ${XSYS4_SRC_DIR}/src/hacks.c
    ${XSYS4_SRC_DIR}/src/heap.c
    ${XSYS4_SRC_DIR}/src/icon.c
    ${XSYS4_SRC_DIR}/src/id_pool.c
    ${XSYS4_SRC_DIR}/src/input.c
    ${XSYS4_SRC_DIR}/src/json.c
    ${XSYS4_SRC_DIR}/src/movie_ffmpeg.c
    ${XSYS4_SRC_DIR}/src/msgqueue.c
    ${XSYS4_SRC_DIR}/src/page.c
    ${XSYS4_SRC_DIR}/src/resume.c
    ${XSYS4_SRC_DIR}/src/savedata.c
    ${XSYS4_SRC_DIR}/src/scene.c
    ${XSYS4_SRC_DIR}/src/screenshot.c
    ${XSYS4_SRC_DIR}/src/sprite.c
    ${XSYS4_SRC_DIR}/src/swf.c
    ${XSYS4_SRC_DIR}/src/system4.c
    ${XSYS4_SRC_DIR}/src/text.c
    ${XSYS4_SRC_DIR}/src/util.c
    ${XSYS4_SRC_DIR}/src/video.c
    ${XSYS4_SRC_DIR}/src/vm.c
    ${XSYS4_SRC_DIR}/src/3d/collision.c
    ${XSYS4_SRC_DIR}/src/3d/debug.c
    ${XSYS4_SRC_DIR}/src/3d/model.c
    ${XSYS4_SRC_DIR}/src/3d/mpr.c
    ${XSYS4_SRC_DIR}/src/3d/parser.c
    ${XSYS4_SRC_DIR}/src/3d/particle.c
    ${XSYS4_SRC_DIR}/src/3d/reign.c
    ${XSYS4_SRC_DIR}/src/3d/renderer.c
    ${XSYS4_SRC_DIR}/src/3d/s3de.c
    ${XSYS4_SRC_DIR}/src/3d/save.c
    ${XSYS4_SRC_DIR}/src/dungeon/dgn.c
    ${XSYS4_SRC_DIR}/src/dungeon/dtx.c
    ${XSYS4_SRC_DIR}/src/dungeon/dungeon.c
    ${XSYS4_SRC_DIR}/src/dungeon/generator.c
    ${XSYS4_SRC_DIR}/src/dungeon/map.c
    ${XSYS4_SRC_DIR}/src/dungeon/mtrand43.c
    ${XSYS4_SRC_DIR}/src/dungeon/polyobj.c
    ${XSYS4_SRC_DIR}/src/dungeon/renderer.c
    ${XSYS4_SRC_DIR}/src/dungeon/skybox.c
    ${XSYS4_SRC_DIR}/src/dungeon/tes.c
    ${XSYS4_SRC_DIR}/src/parts/activity.c
    ${XSYS4_SRC_DIR}/src/parts/button.c
    ${XSYS4_SRC_DIR}/src/parts/checkbox.c
    ${XSYS4_SRC_DIR}/src/parts/construction.c
    ${XSYS4_SRC_DIR}/src/parts/debug.c
    ${XSYS4_SRC_DIR}/src/parts/flash.c
    ${XSYS4_SRC_DIR}/src/parts/flat.c
    ${XSYS4_SRC_DIR}/src/parts/input.c
    ${XSYS4_SRC_DIR}/src/parts/layoutbox.c
    ${XSYS4_SRC_DIR}/src/parts/message.c
    ${XSYS4_SRC_DIR}/src/parts/motion.c
    ${XSYS4_SRC_DIR}/src/parts/parts.c
    ${XSYS4_SRC_DIR}/src/parts/radiobox.c
    ${XSYS4_SRC_DIR}/src/parts/render.c
    ${XSYS4_SRC_DIR}/src/parts/scrollbar.c
    ${XSYS4_SRC_DIR}/src/parts/text.c
    ${XSYS4_SRC_DIR}/src/parts/save.c
    ${XSYS4_SRC_DIR}/src/parts/widget.c
    ${XSYS4_SRC_DIR}/src/hll/ACXLoader.c
    ${XSYS4_SRC_DIR}/src/hll/ADVSYS.c
    ${XSYS4_SRC_DIR}/src/hll/AFAFactory.c
    ${XSYS4_SRC_DIR}/src/hll/AliceLogo.c
    ${XSYS4_SRC_DIR}/src/hll/AliceLogo2.c
    ${XSYS4_SRC_DIR}/src/hll/AliceLogo3.c
    ${XSYS4_SRC_DIR}/src/hll/AliceLogo4.c
    ${XSYS4_SRC_DIR}/src/hll/AliceLogo5.c
    ${XSYS4_SRC_DIR}/src/hll/AnteaterADVEngine.c
    ${XSYS4_SRC_DIR}/src/hll/Array.c
    ${XSYS4_SRC_DIR}/src/hll/BanMisc.c
    ${XSYS4_SRC_DIR}/src/hll/Bitarray.c
    ${XSYS4_SRC_DIR}/src/hll/CalcTable.c
    ${XSYS4_SRC_DIR}/src/hll/CGManager.c
    ${XSYS4_SRC_DIR}/src/hll/CharSpriteManager.c
    ${XSYS4_SRC_DIR}/src/hll/ChipmunkSpriteEngine.c
    ${XSYS4_SRC_DIR}/src/hll/ChrLoader.c
    ${XSYS4_SRC_DIR}/src/hll/CommonSystemData.c
    ${XSYS4_SRC_DIR}/src/hll/Confirm.c
    ${XSYS4_SRC_DIR}/src/hll/Confirm2.c
    ${XSYS4_SRC_DIR}/src/hll/Confirm3.c
    ${XSYS4_SRC_DIR}/src/hll/CrayfishLogViewer.c
    ${XSYS4_SRC_DIR}/src/hll/Cursor.c
    ${XSYS4_SRC_DIR}/src/hll/DALKDemo.c
    ${XSYS4_SRC_DIR}/src/hll/DALKEDemo.c
    ${XSYS4_SRC_DIR}/src/hll/Data.c
    ${XSYS4_SRC_DIR}/src/hll/DataFile.c
    ${XSYS4_SRC_DIR}/src/hll/Discord.c
    ${XSYS4_SRC_DIR}/src/hll/DrawDungeon.c
    ${XSYS4_SRC_DIR}/src/hll/DrawEffect.c
    ${XSYS4_SRC_DIR}/src/hll/DrawGraph.c
    ${XSYS4_SRC_DIR}/src/hll/DrawMovie.c
    ${XSYS4_SRC_DIR}/src/hll/DrawNumeral.c
    ${XSYS4_SRC_DIR}/src/hll/DrawPluginManager.c
    ${XSYS4_SRC_DIR}/src/hll/DrawRain.c
    ${XSYS4_SRC_DIR}/src/hll/DrawRipple.c
    ${XSYS4_SRC_DIR}/src/hll/DrawSimpleText.c
    ${XSYS4_SRC_DIR}/src/hll/DrawSnow.c
    ${XSYS4_SRC_DIR}/src/hll/File.c
    ${XSYS4_SRC_DIR}/src/hll/File2.c
    ${XSYS4_SRC_DIR}/src/hll/FileOperation.c
    ${XSYS4_SRC_DIR}/src/hll/FillAngle.c
    ${XSYS4_SRC_DIR}/src/hll/GoatGUIEngine.c
    ${XSYS4_SRC_DIR}/src/hll/Gpx2Plus.c
    ${XSYS4_SRC_DIR}/src/hll/GUIEngine.c
    ${XSYS4_SRC_DIR}/src/hll/HTTPDownloader.c
    ${XSYS4_SRC_DIR}/src/hll/iarray.c
    ${XSYS4_SRC_DIR}/src/hll/IbisInputEngine.c
    ${XSYS4_SRC_DIR}/src/hll/InputDevice.c
    ${XSYS4_SRC_DIR}/src/hll/InputString.c
    ${XSYS4_SRC_DIR}/src/hll/KiwiSoundEngine.c
    ${XSYS4_SRC_DIR}/src/hll/LoadCG.c
    ${XSYS4_SRC_DIR}/src/hll/MADLoader.c
    ${XSYS4_SRC_DIR}/src/hll/MainEXFile.c
    ${XSYS4_SRC_DIR}/src/hll/MainSurface.c
    ${XSYS4_SRC_DIR}/src/hll/MamanyoDemo.c
    ${XSYS4_SRC_DIR}/src/hll/MamanyoSDemo.c
    ${XSYS4_SRC_DIR}/src/hll/MarmotModelEngine.c
    ${XSYS4_SRC_DIR}/src/hll/Math.c
    ${XSYS4_SRC_DIR}/src/hll/MapLoader.c
    ${XSYS4_SRC_DIR}/src/hll/MenuMsg.c
    ${XSYS4_SRC_DIR}/src/hll/MonsterInfo.c
    ${XSYS4_SRC_DIR}/src/hll/MsgLogManager.c
    ${XSYS4_SRC_DIR}/src/hll/MsgLogViewer.c
    ${XSYS4_SRC_DIR}/src/hll/MsgSkip.c
    ${XSYS4_SRC_DIR}/src/hll/MusicSystem.c
    ${XSYS4_SRC_DIR}/src/hll/NewFont.c
    ${XSYS4_SRC_DIR}/src/hll/OutputLog.c
    ${XSYS4_SRC_DIR}/src/hll/P3MapSprite.c
    ${XSYS4_SRC_DIR}/src/hll/P3SquareSprite.c
    ${XSYS4_SRC_DIR}/src/hll/PassRegister.c
    ${XSYS4_SRC_DIR}/src/hll/PastelChime2.c
    ${XSYS4_SRC_DIR}/src/hll/PartsEngine.c
    ${XSYS4_SRC_DIR}/src/hll/PixelRestore.c
    ${XSYS4_SRC_DIR}/src/hll/PlayDemo.c
    ${XSYS4_SRC_DIR}/src/hll/PlayMovie.c
    ${XSYS4_SRC_DIR}/src/hll/ReignEngine.c
    ${XSYS4_SRC_DIR}/src/hll/SACT2.c
    ${XSYS4_SRC_DIR}/src/hll/SengokuRanceFont.c
    ${XSYS4_SRC_DIR}/src/hll/SoundFilePlayer.c
    ${XSYS4_SRC_DIR}/src/hll/Sound2ex.c
    ${XSYS4_SRC_DIR}/src/hll/StoatSpriteEngine.c
    ${XSYS4_SRC_DIR}/src/hll/StretchHelper.c
    ${XSYS4_SRC_DIR}/src/hll/SystemService.c
    ${XSYS4_SRC_DIR}/src/hll/SystemServiceEx.c
    ${XSYS4_SRC_DIR}/src/hll/Timer.c
    ${XSYS4_SRC_DIR}/src/hll/Toushin3Loader.c
    ${XSYS4_SRC_DIR}/src/hll/vmAnime.c
    ${XSYS4_SRC_DIR}/src/hll/vmArray.c
    ${XSYS4_SRC_DIR}/src/hll/vmCG.c
    ${XSYS4_SRC_DIR}/src/hll/vmChrLoader.c
    ${XSYS4_SRC_DIR}/src/hll/vmCursor.c
    ${XSYS4_SRC_DIR}/src/hll/vmDalkGaiden.c
    ${XSYS4_SRC_DIR}/src/hll/vmData.c
    ${XSYS4_SRC_DIR}/src/hll/vmDialog.c
    ${XSYS4_SRC_DIR}/src/hll/vmDrawGauge.c
    ${XSYS4_SRC_DIR}/src/hll/vmDrawMsg.c
    ${XSYS4_SRC_DIR}/src/hll/vmDrawNumber.c
    ${XSYS4_SRC_DIR}/src/hll/vmFile.c
    ${XSYS4_SRC_DIR}/src/hll/vmGraph.c
    ${XSYS4_SRC_DIR}/src/hll/vmGraphQuake.c
    ${XSYS4_SRC_DIR}/src/hll/vmKey.c
    ${XSYS4_SRC_DIR}/src/hll/vmMapLoader.c
    ${XSYS4_SRC_DIR}/src/hll/vmMsgLog.c
    ${XSYS4_SRC_DIR}/src/hll/vmMusic.c
    ${XSYS4_SRC_DIR}/src/hll/vmSound.c
    ${XSYS4_SRC_DIR}/src/hll/vmSprite.c
    ${XSYS4_SRC_DIR}/src/hll/vmString.c
    ${XSYS4_SRC_DIR}/src/hll/vmSurface.c
    ${XSYS4_SRC_DIR}/src/hll/vmSystem.c
    ${XSYS4_SRC_DIR}/src/hll/vmTimer.c
    ${XSYS4_SRC_DIR}/src/hll/ValueEncryption.c
    ${XSYS4_SRC_DIR}/src/hll/VSFile.c
)

set_source_files_properties(
    "${LIBSYS4_GEN_DIR}/ini_parser.tab.c"
    "${LIBSYS4_GEN_DIR}/ini_lexer.yy.c"
    "${LIBSYS4_SRC_DIR}/src/ini.c"
    PROPERTIES COMPILE_FLAGS "-include \"${LIBSYS4_SRC_DIR}/src/ini_parser_types.h\""
)

add_library(GalCoreXSystem4 STATIC
    gal_core_xsystem4.cpp
    ${LIBSYS4_SOURCES}
    ${XSYS4_SOURCES}
)

target_include_directories(GalCoreXSystem4 PRIVATE
    ${GAL_COREABI_INCLUDE}
    ${GAL_SYSROOT}/include
    ${GAL_SYSROOT}/include/SDL2
    ${GAL_SYSROOT}/include/freetype2
    ${XSYS4_SRC_DIR}/include
    ${XSYS4_SRC_DIR}/src
    ${LIBSYS4_SRC_DIR}/include
    ${LIBSYS4_SRC_DIR}/src
    ${LIBSYS4_GEN_DIR}
)

target_compile_definitions(GalCoreXSystem4 PRIVATE
    USE_GLES=1
    RELEASE=1
    _DEFAULT_SOURCE=1
    "XSYS4_DATA_DIR=\".\""
    "SDL_MAIN_HANDLED=1"
)

target_compile_options(GalCoreXSystem4 PRIVATE
    -fvisibility=hidden
    -fno-common
    -Wno-unused-parameter
    -Wno-sign-compare
    -Wno-missing-field-initializers
)

install(TARGETS GalCoreXSystem4
    ARCHIVE DESTINATION lib
)
