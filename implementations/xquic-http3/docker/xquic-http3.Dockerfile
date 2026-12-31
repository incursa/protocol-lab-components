FROM gcc:15.2.0-bookworm@sha256:9ca91b05c7b07d2979f16413e8b2cd6ec8a7c80ffca4121ccab0aeba33f90460 AS build
COPY docker/root-index.c /src/root-index.c
RUN gcc -O2 -Wall -Wextra -Werror -fPIC -shared -o /root-index.so /src/root-index.c

FROM ghcr.io/alibaba/xquic/xquic-interop@sha256:875df1e9935c6a07e26d7b5ae14df9edd06703061ce35920234a97d6991c58e0

COPY --from=build /root-index.so /xquic_bin/root-index.so

ENTRYPOINT []
CMD ["bash"]
