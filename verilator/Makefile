# use `make -n` to view constructed commands
# Locate Verilator's runtime headers and sources from the active installation.
# VERILATOR_INC may still be overridden for a custom installation.

MEM_PATH   ?= "../verilog/verif/data/rv32ui-p-add.x"
LINE_COUNT := $(strip $(shell wc -l < $(MEM_PATH)))
MEM_DEPTH  ?= 1048576

# Variables for paths and flags
VERILATOR = verilator
CXX = g++
CXXFLAGS = -O3 -shared -fPIC
V_SOURCE = "../verilog/design"
V_FLAGS = --public-flat-rw
V_FLAGS += -DMEM_PATH="\$(MEM_PATH)\"
V_FLAGS += -DMEM_DEPTH=$(MEM_DEPTH)
V_FLAGS += -DLINE_COUNT=$(LINE_COUNT)
V_FLAGS += -I../verilog/design/ -I../verilog/design/code/
V_FLAGS += -Wno-DEFOVERRIDE
VERILOG_TOP = ../verilog/design/design_wrapper.v

SS_V_FLAGS = --public-flat-rw
SS_V_FLAGS += -DMEM_PATH="\$(MEM_PATH)\"
SS_V_FLAGS += -DMEM_DEPTH=$(MEM_DEPTH)
SS_V_FLAGS += -DLINE_COUNT=$(LINE_COUNT)
SS_V_FLAGS += -I../verilog_ss/design/ -I../verilog_ss/design/code/
SS_VERILOG_TOP = ../verilog_ss/design/design_wrapper.v

# Detect the host OS and pick the matching native library name and flags.
#   Darwin -> libdesign_wrapper.dylib (universal: Apple Silicon + Intel)
#   Linux  -> libdesign_wrapper.so    (includes WSL)
#   MSYS2 / MinGW / Cygwin on Windows -> design_wrapper.dll
UNAME_S := $(shell uname -s)
VERILATOR_ROOT ?= $(shell $(VERILATOR) --getenv VERILATOR_ROOT)
VERILATOR_INC ?= $(VERILATOR_ROOT)/include

# MinGW compiler used to cross-compile Windows DLLs from Linux/WSL/macOS
MINGW_CXX ?= x86_64-w64-mingw32-g++

ifeq ($(UNAME_S),Darwin)
    MAC_ARCHS ?= -arch arm64 -arch x86_64
    CXXFLAGS = -O3 -fPIC -dynamiclib $(MAC_ARCHS)
    LIB_PREFIX = lib
    LIB_EXT = dylib
else ifneq ($(filter MINGW% MSYS% CYGWIN%,$(UNAME_S)),)
    CXXFLAGS = -O3 -shared
    LIB_PREFIX =
    LIB_EXT = dll
    # On Windows the host compiler builds the DLLs directly
    MINGW_CXX = $(CXX)
else
    CXXFLAGS = -O3 -shared -fPIC
    LIB_PREFIX = lib
    LIB_EXT = so
endif

OBJ_DIR = obj_dir
SS_OBJ_DIR = obj_dir_ss
LIB_NAME = $(LIB_PREFIX)design_wrapper.$(LIB_EXT)
SS_LIB_NAME = $(LIB_PREFIX)design_wrapper_ss.$(LIB_EXT)
UNITY_PLUGINS_DIR ?= ../unity/Assets/Plugins

# `make` builds the library for this machine, plus the Windows DLLs when a
# MinGW cross-compiler is installed (so WSL users get both, as before).
ifeq ($(LIB_EXT),dll)
    DEFAULT_TARGETS = dll
else ifneq ($(shell command -v $(MINGW_CXX) 2>/dev/null),)
    DEFAULT_TARGETS = bridge dll
else
    DEFAULT_TARGETS = bridge
endif

# Remove the old plugin before copying: overwriting a library in place while
# Unity has it loaded can crash the editor (notably on macOS).
define install_plugin
rm -f $(UNITY_PLUGINS_DIR)/$(1)
cp $(1) $(UNITY_PLUGINS_DIR)/$(1)
endef

# Default target
all: $(DEFAULT_TARGETS)

# Step 1: Run Verilator to generate C++ headers/classes
verilog: clean-generated
	# basic pipeline
	$(VERILATOR) -cc $(VERILOG_TOP) -Mdir $(OBJ_DIR) \
		$(V_FLAGS)
	# superscalar
	$(VERILATOR) -cc $(SS_VERILOG_TOP) -Mdir $(SS_OBJ_DIR) \
		$(SS_V_FLAGS)

# Step 2: Compile the bridge into shared libraries for this machine's OS
bridge: verilog
	$(CXX) $(CXXFLAGS) -o $(LIB_NAME) \
		-I $(OBJ_DIR) \
		-I $(VERILATOR_INC) \
		-I $(VERILATOR_INC)/vltstd \
		$(VERILATOR_INC)/verilated.cpp \
		$(VERILATOR_INC)/verilated_threads.cpp \
		$(OBJ_DIR)/Vdesign_wrapper*.cpp \
		bridge.cpp
	$(CXX) $(CXXFLAGS) -o $(SS_LIB_NAME) \
		-I $(SS_OBJ_DIR) \
		-I $(VERILATOR_INC) \
		-I $(VERILATOR_INC)/vltstd \
		$(VERILATOR_INC)/verilated.cpp \
		$(VERILATOR_INC)/verilated_threads.cpp \
		$(SS_OBJ_DIR)/Vdesign_wrapper*.cpp \
		bridge_superscalar.cpp
	$(call install_plugin,$(LIB_NAME))
	$(call install_plugin,$(SS_LIB_NAME))

# Build the Windows DLLs and copy them to Unity's Plugins folder.
# Uses the MinGW cross-compiler on Linux/WSL/macOS, or the host compiler on Windows.
# WARNING: on Windows, Unity must be closed before this command will succeed
dll: verilog
	$(MINGW_CXX) -O3 -shared -o design_wrapper.dll \
		-I $(OBJ_DIR) \
		-I $(VERILATOR_INC) \
		-I $(VERILATOR_INC)/vltstd \
		$(VERILATOR_INC)/verilated.cpp \
		$(VERILATOR_INC)/verilated_threads.cpp \
		$(OBJ_DIR)/Vdesign_wrapper*.cpp \
		bridge.cpp
	$(call install_plugin,design_wrapper.dll)
	$(MINGW_CXX) -O3 -shared -o design_wrapper_ss.dll \
		-I $(SS_OBJ_DIR) \
		-I $(VERILATOR_INC) \
		-I $(VERILATOR_INC)/vltstd \
		$(VERILATOR_INC)/verilated.cpp \
		$(VERILATOR_INC)/verilated_threads.cpp \
		$(SS_OBJ_DIR)/Vdesign_wrapper*.cpp \
		bridge_superscalar.cpp
	$(call install_plugin,design_wrapper_ss.dll)

# Utility to clean up generated verilator, shared library files (not Unity)
clean:
	rm -rf $(OBJ_DIR) $(LIB_NAME) design_wrapper.dll $(SS_OBJ_DIR) $(SS_LIB_NAME) design_wrapper_ss.dll

# Generated C++ files must be removed before re-Verilating, especially when
# switching Verilator versions, because newer releases can emit a different
# file set and leave incompatible stale sources in the output directory.
clean-generated:
	rm -rf $(OBJ_DIR) $(SS_OBJ_DIR)

.PHONY: all verilog bridge dll clean clean-generated
