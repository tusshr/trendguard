# The bot on a Linux server: MetaTrader 5 under Wine, on a screen nobody sees.
# Needs run/prefix/: a Wine folder with MetaTrader 5 from Exness installed in it.
# MetaTrader may not be handed out, so that folder is not in this repository.
FROM registry.fedoraproject.org/fedora:45
ADD --checksum=sha256:fc14d129e6c8944b2f0bfe92740ca114ddfd4c6c4b513703fb7eff6b050fcfc8 \
    https://github.com/Kron4ek/Wine-Builds/releases/download/11.23/wine-11.23-staging-amd64-wow64.tar.xz /tmp/wine.tar.xz
RUN dnf -y install --setopt=install_weak_deps=False xorg-x11-server-Xvfb procps-ng xz tar ImageMagick \
      freetype fontconfig gnutls libX11 libXext libXrandr libXcursor libXi libXcomposite libXrender libXfixes dejavu-sans-fonts \
    && dnf clean all && mkdir /opt/wine && tar -xJf /tmp/wine.tar.xz -C /opt/wine --strip-components=1 && rm /tmp/wine.tar.xz \
    && useradd -m mt5
ENV WINEPREFIX=/home/mt5/.mt5 WINEDEBUG=-all DISPLAY=:99
USER mt5
COPY --chown=mt5:mt5 run/prefix /home/mt5/.mt5
WORKDIR "/home/mt5/.mt5/drive_c/Program Files/MetaTrader 5 EXNESS"
COPY --chown=mt5:mt5 bot/Core.mqh bot/Remote.mqh bot/TrendGuard.mq5 MQL5/Experts/TrendGuard/
# MetaEditor's exit code means nothing: only a new .ex5 file proves that it worked.
RUN Xvfb :99 & sleep 2; /opt/wine/bin/wine MetaEditor64.exe /portable '/compile:MQL5\Experts\TrendGuard\TrendGuard.mq5' /log:c.log; \
    iconv -f utf-16 -t utf-8 c.log | grep Result; rm c.log; /opt/wine/bin/wineserver -k; test -s MQL5/Experts/TrendGuard/TrendGuard.ex5
COPY --chown=mt5:mt5 run/start.sh /home/mt5/
RUN mkdir /home/mt5/account
HEALTHCHECK --interval=30s --start-period=3m CMD find MQL5/Files/TrendGuard.status -mmin -1 | grep -q .
CMD ["bash", "/home/mt5/start.sh"]
