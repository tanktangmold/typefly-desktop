#!/bin/zsh
# 0.9.0 按住说话的本机识别：把 whisper.cpp（MIT）和 asr/typefly_asr.cpp 交叉编成 Windows 64 位 DLL，放到 asr/bin/。
#   tools/build_asr.sh <whisper.cpp 源码文件夹>
# 编两份：typefly_asr.dll（AVX2 + FMA + F16C，2013 年以后的 CPU）和 typefly_asr_sse.dll（只用 SSE4.2，给没有 AVX2 的老 CPU）。
# 都是静态链接（不要 OpenMP、不要别的 DLL）。build.sh 把 asr/bin 里的两个 DLL 放进安装包；模型不放（设置里下载）
set -e
cd "${0:A:h}/.."
SRC=${1:?whisper.cpp 源码文件夹}
SRC=${SRC:A}
WORK=${TMPDIR:-/tmp}/typefly-asr-build
mkdir -p asr/bin $WORK
cat > $WORK/mingw64.cmake <<'EOF'
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_PROCESSOR x86_64)
set(CMAKE_C_COMPILER x86_64-w64-mingw32-gcc)
set(CMAKE_CXX_COMPILER x86_64-w64-mingw32-g++)
set(CMAKE_RC_COMPILER x86_64-w64-mingw32-windres)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
EOF

one() {   # $1 = 名字，其余 = cmake 选项
  local name=$1; shift
  local b=$WORK/$name
  cmake -S $SRC -B $b -DCMAKE_TOOLCHAIN_FILE=$WORK/mingw64.cmake -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF \
    -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DGGML_CCACHE=OFF -DGGML_BACKEND_DL=OFF -DGGML_CPU_ALL_VARIANTS=OFF "$@" > $b.cmake.log
  cmake --build $b -j 8 --target whisper > $b.build.log
  local libs=($(find $b -name 'libwhisper.a') $(find $b -name '*ggml.a') $(find $b -name '*ggml-cpu.a') $(find $b -name '*ggml-base.a'))
  x86_64-w64-mingw32-g++ -std=c++17 -O2 -shared -static -static-libgcc -static-libstdc++ -I$SRC/include -I$SRC/ggml/include \
    asr/typefly_asr.cpp -Wl,--start-group $libs -Wl,--end-group -o asr/bin/$name.dll
  x86_64-w64-mingw32-strip asr/bin/$name.dll
  ls -l asr/bin/$name.dll
}
one typefly_asr -DGGML_SSE42=ON -DGGML_AVX=ON -DGGML_AVX2=ON -DGGML_FMA=ON -DGGML_F16C=ON -DGGML_BMI2=ON
one typefly_asr_sse -DGGML_SSE42=ON -DGGML_AVX=OFF -DGGML_AVX2=OFF -DGGML_FMA=OFF -DGGML_F16C=OFF -DGGML_BMI2=OFF
cp $SRC/LICENSE asr/bin/WHISPER_LICENSE.txt
