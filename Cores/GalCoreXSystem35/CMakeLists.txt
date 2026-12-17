cmake_minimum_required(VERSION 3.16)
project(GalCoreXSystem35 LANGUAGES C CXX)

set(CMAKE_C_STANDARD 99)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_C_VISIBILITY_PRESET hidden)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

set(XSYS35_SRC_DIR "" CACHE PATH "Path to nunuhara/xsystem35-sdl2 checkout")
set(GAL_SYSROOT "" CACHE PATH "Path to prebuilt iOS sysroot")
set(GAL_COREABI_INCLUDE "" CACHE PATH "Path to CoreABI/include")

if(NOT EXISTS "${XSYS35_SRC_DIR}/src/xsystem35.c")
    message(FATAL_ERROR "XSYS35_SRC_DIR does not point to valid xsystem35-sdl2 source: ${XSYS35_SRC_DIR}")
endif()

set(XSYS35_CORE_SOURCES
    "${XSYS35_SRC_DIR}/src/xsystem35.c"
    "${XSYS35_SRC_DIR}/src/dri.c"
    "${XSYS35_SRC_DIR}/src/ald_manager.c"
    "${XSYS35_SRC_DIR}/src/cache.c"
    "${XSYS35_SRC_DIR}/src/pcm.sdlmixer.c"
    "${XSYS35_SRC_DIR}/src/bgm.sdlmixer.c"
    "${XSYS35_SRC_DIR}/src/cdrom.empty.c"
    "${XSYS35_SRC_DIR}/src/cdrom.mp3.c"
    "${XSYS35_SRC_DIR}/src/midi.sdlmixer.c"
    "${XSYS35_SRC_DIR}/src/sdl_video.c"
    "${XSYS35_SRC_DIR}/src/sdl_mode.c"
    "${XSYS35_SRC_DIR}/src/sdl_draw.c"
    "${XSYS35_SRC_DIR}/src/sdl_event.c"
    "${XSYS35_SRC_DIR}/src/sdl_image.c"
    "${XSYS35_SRC_DIR}/src/sdl_cursor.c"
    "${XSYS35_SRC_DIR}/src/image.c"
    "${XSYS35_SRC_DIR}/src/font_freetype2.c"
    "${XSYS35_SRC_DIR}/src/cp932tojis0213.c"
    "${XSYS35_SRC_DIR}/src/font_sdlttf.c"
    "${XSYS35_SRC_DIR}/src/menu_null.c"
    "${XSYS35_SRC_DIR}/src/joystick_dmy.c"
    "${XSYS35_SRC_DIR}/src/cmdb.c"
    "${XSYS35_SRC_DIR}/src/cmdc.c"
    "${XSYS35_SRC_DIR}/src/cmdd.c"
    "${XSYS35_SRC_DIR}/src/cmde.c"
    "${XSYS35_SRC_DIR}/src/cmdf.c"
    "${XSYS35_SRC_DIR}/src/cmdg.c"
    "${XSYS35_SRC_DIR}/src/cmdh.c"
    "${XSYS35_SRC_DIR}/src/cmdi.c"
    "${XSYS35_SRC_DIR}/src/cmdj.c"
    "${XSYS35_SRC_DIR}/src/cmdk.c"
    "${XSYS35_SRC_DIR}/src/cmdl.c"
    "${XSYS35_SRC_DIR}/src/cmdm.c"
    "${XSYS35_SRC_DIR}/src/cmdn.c"
    "${XSYS35_SRC_DIR}/src/cmdo.c"
    "${XSYS35_SRC_DIR}/src/cmdp.c"
    "${XSYS35_SRC_DIR}/src/cmdq.c"
    "${XSYS35_SRC_DIR}/src/cmds.c"
    "${XSYS35_SRC_DIR}/src/cmdt.c"
    "${XSYS35_SRC_DIR}/src/cmdu.c"
    "${XSYS35_SRC_DIR}/src/cmdv.c"
    "${XSYS35_SRC_DIR}/src/cmdw.c"
    "${XSYS35_SRC_DIR}/src/cmdy.c"
    "${XSYS35_SRC_DIR}/src/cmdz.c"
    "${XSYS35_SRC_DIR}/src/cmd2F.c"
    "${XSYS35_SRC_DIR}/src/cmd2F60.c"
    "${XSYS35_SRC_DIR}/src/pms.c"
    "${XSYS35_SRC_DIR}/src/vsp.c"
    "${XSYS35_SRC_DIR}/src/bmp.c"
    "${XSYS35_SRC_DIR}/src/qnt.c"
    "${XSYS35_SRC_DIR}/src/jpeg.c"
    "${XSYS35_SRC_DIR}/src/music.c"
    "${XSYS35_SRC_DIR}/src/music_cdrom.c"
    "${XSYS35_SRC_DIR}/src/music_midi.c"
    "${XSYS35_SRC_DIR}/src/midi.c"
    "${XSYS35_SRC_DIR}/src/cdrom.c"
    "${XSYS35_SRC_DIR}/src/LittleEndian.c"
    "${XSYS35_SRC_DIR}/src/counter.c"
    "${XSYS35_SRC_DIR}/src/input.c"
    "${XSYS35_SRC_DIR}/src/profile.c"
    "${XSYS35_SRC_DIR}/src/mt19937-1.c"
    "${XSYS35_SRC_DIR}/src/utfsjis.c"
    "${XSYS35_SRC_DIR}/src/filecheck.c"
    "${XSYS35_SRC_DIR}/src/cali.c"
    "${XSYS35_SRC_DIR}/src/scenario.c"
    "${XSYS35_SRC_DIR}/src/variable.c"
    "${XSYS35_SRC_DIR}/src/cmd_check.c"
    "${XSYS35_SRC_DIR}/src/hankana2sjis.c"
    "${XSYS35_SRC_DIR}/src/nact.c"
    "${XSYS35_SRC_DIR}/src/selection.c"
    "${XSYS35_SRC_DIR}/src/message.c"
    "${XSYS35_SRC_DIR}/src/savedata.c"
    "${XSYS35_SRC_DIR}/src/hankaku.c"
    "${XSYS35_SRC_DIR}/src/s39ain.c"
    "${XSYS35_SRC_DIR}/src/texthook.c"
    "${XSYS35_SRC_DIR}/src/ags.c"
    "${XSYS35_SRC_DIR}/src/font.c"
    "${XSYS35_SRC_DIR}/src/flood.c"
    "${XSYS35_SRC_DIR}/src/cg.c"
    "${XSYS35_SRC_DIR}/src/ecopy.c"
    "${XSYS35_SRC_DIR}/src/antialiase.c"
    "${XSYS35_SRC_DIR}/src/alpha_plane.c"
    "${XSYS35_SRC_DIR}/src/cursor.c"
    "${XSYS35_SRC_DIR}/src/network.c"
)

set(XSYS35_MODULE_SOURCES
    "${XSYS35_SRC_DIR}/modules/modules.c"
    "${XSYS35_SRC_DIR}/modules/AliceLogo/AliceLogo.c"
    "${XSYS35_SRC_DIR}/modules/Confirm/Confirm.c"
    "${XSYS35_SRC_DIR}/modules/Gpx/Gpx.c"
    "${XSYS35_SRC_DIR}/modules/Gpx/effectcopy.c"
    "${XSYS35_SRC_DIR}/modules/Math/Math.c"
    "${XSYS35_SRC_DIR}/modules/MsgSkip/MsgSkip.c"
    "${XSYS35_SRC_DIR}/modules/NIGHTDLL/NIGHTDLL.c"
    "${XSYS35_SRC_DIR}/modules/NIGHTDLL/nt_scenario.c"
    "${XSYS35_SRC_DIR}/modules/NIGHTDLL/sactcg.c"
    "${XSYS35_SRC_DIR}/modules/NIGHTDLL/sactstring.c"
    "${XSYS35_SRC_DIR}/modules/NIGHTDLL/sprite.c"
    "${XSYS35_SRC_DIR}/modules/NIGHTDLL/sprite_draw.c"
    "${XSYS35_SRC_DIR}/modules/NIGHTDLL/sprite_update.c"
    "${XSYS35_SRC_DIR}/modules/NIGHTDLL/sprite_eupdate.c"
    "${XSYS35_SRC_DIR}/modules/NIGHTDLL/nt_event.c"
    "${XSYS35_SRC_DIR}/modules/NIGHTDLL/nt_msg.c"
    "${XSYS35_SRC_DIR}/modules/NIGHTDLL/nt_sel.c"
    "${XSYS35_SRC_DIR}/modules/NIGHTDLL/nt_graph.c"
    "${XSYS35_SRC_DIR}/modules/NIGHTDLL/nt_sound.c"
    "${XSYS35_SRC_DIR}/modules/NightDemonDemo/NightDemonDemo.c"
    "${XSYS35_SRC_DIR}/modules/NightDemonDemo/ndd.c"
    "${XSYS35_SRC_DIR}/modules/NightDemonDemo/jpeg2surface.c"
    "${XSYS35_SRC_DIR}/modules/RandMT/RandMT.c"
    "${XSYS35_SRC_DIR}/modules/SACT/SACT.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sactcg.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sactsound.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sactbgm.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sacttimer.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sactstring.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sactcrypto.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sactchart.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sactamask.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sactlog.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_event.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_tevent.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_move.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_anime.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_get.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_put.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_switch.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_sel.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_msg.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_draw.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_update.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_eupdate.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_quake.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_keywait.c"
    "${XSYS35_SRC_DIR}/modules/SACT/screen_quake.c"
    "${XSYS35_SRC_DIR}/modules/SACT/sprite_xmenu.c"
    "${XSYS35_SRC_DIR}/modules/ShArray/ShArray.c"
    "${XSYS35_SRC_DIR}/modules/ShCalc/ShCalc.c"
    "${XSYS35_SRC_DIR}/modules/ShGraph/ShGraph.c"
    "${XSYS35_SRC_DIR}/modules/ShPort/ShPort.c"
    "${XSYS35_SRC_DIR}/modules/ShSound/ShSound.c"
    "${XSYS35_SRC_DIR}/modules/ShString/ShString.c"
    "${XSYS35_SRC_DIR}/modules/dDemo/dDemo.c"
    "${XSYS35_SRC_DIR}/modules/eDemo/eDemo.c"
    "${XSYS35_SRC_DIR}/modules/eeDemo/eeDemo.c"
    "${XSYS35_SRC_DIR}/modules/nDEMO/nDEMO.c"
    "${XSYS35_SRC_DIR}/modules/nDEMOE/nDEMOE.c"
    "${XSYS35_SRC_DIR}/modules/oDEMO/oDEMO.c"
    "${XSYS35_SRC_DIR}/modules/oujimisc/oujimisc.c"
    "${XSYS35_SRC_DIR}/modules/tDemo/tDemo.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph.c"
    "${XSYS35_SRC_DIR}/modules/lib/surface.c"
    "${XSYS35_SRC_DIR}/modules/lib/cg.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_expandcolor_blend.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_fillrect.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_fillrect_amap.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_fillrect_acolor.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_rect.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_copy.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_copy_amap.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_copy_bright.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_copy_whiteout.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_blend_amap.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_blend_screen.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_saturadd_amap.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_draw_amap.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_stretch.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_cg.c"
    "${XSYS35_SRC_DIR}/modules/lib/graph_buller.c"
    "${XSYS35_SRC_DIR}/modules/lib/gre_blend_useamap.c"
    "${XSYS35_SRC_DIR}/modules/lib/gre_blend.c"
    "${XSYS35_SRC_DIR}/modules/lib/gre_blend_screen.c"
    "${XSYS35_SRC_DIR}/modules/lib/alk.c"
    "${XSYS35_SRC_DIR}/modules/lib/drawtext.c"
    "${XSYS35_SRC_DIR}/modules/lib/list.c"
)

add_library(GalCoreXSystem35 STATIC
    gal_core_xsystem35.cpp
    ${XSYS35_CORE_SOURCES}
    ${XSYS35_MODULE_SOURCES}
)

target_include_directories(GalCoreXSystem35 PRIVATE
    "${XSYS35_SRC_DIR}/src"
    "${XSYS35_SRC_DIR}/modules"
    "${XSYS35_SRC_DIR}/modules/lib"
    "${GAL_COREABI_INCLUDE}"
    "${GAL_SYSROOT}/include/freetype2"
    "${GAL_SYSROOT}/include/SDL2"
    "${GAL_SYSROOT}/include"
)

target_compile_definitions(GalCoreXSystem35 PRIVATE
    GALNEXUS_IOS_HOST
    HAVE_CONFIG_H
)

target_compile_options(GalCoreXSystem35 PRIVATE
    -fvisibility=hidden
    -fvisibility-inlines-hidden
    $<$<COMPILE_LANGUAGE:C>:-fno-common>
)

set_source_files_properties(${XSYS35_CORE_SOURCES} ${XSYS35_MODULE_SOURCES} PROPERTIES
    COMPILE_OPTIONS "-Wno-everything"
)

install(TARGETS GalCoreXSystem35
    ARCHIVE DESTINATION lib
)
