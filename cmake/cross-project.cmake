# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson

set_property(DIRECTORY PROPERTY EP_STEP_TARGETS download)

# Piper uses the package headers here and opens the runtime in its own group.
add_library(onnxruntime::onnxruntime INTERFACE IMPORTED)
set_target_properties(onnxruntime::onnxruntime PROPERTIES
    INTERFACE_INCLUDE_DIRECTORIES "${PIPER_ORT_INCLUDE}"
    INTERFACE_COMPILE_DEFINITIONS ORT_API_MANUAL_INIT)
