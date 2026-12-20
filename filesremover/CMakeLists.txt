cmake_minimum_required(VERSION 3.16)
project(safeclean LANGUAGES CXX)

add_executable(safeclean src/main.cpp)
target_compile_features(safeclean PRIVATE cxx_std_17)
set_target_properties(safeclean PROPERTIES
    CXX_EXTENSIONS OFF
    # Исполняемый файл всегда лежит в build/ (удобно для clean.bat / clean.sh),
    # в том числе при многоконфигурационных генераторах Visual Studio.
    RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}"
)
foreach(config IN ITEMS DEBUG RELEASE RELWITHDEBINFO MINSIZEREL)
    set_target_properties(safeclean PROPERTIES
        "RUNTIME_OUTPUT_DIRECTORY_${config}" "${CMAKE_BINARY_DIR}")
endforeach()

if(MSVC)
    target_compile_options(safeclean PRIVATE /W4 /utf-8 /EHsc)
else()
    target_compile_options(safeclean PRIVATE -Wall -Wextra -Wpedantic)
endif()
