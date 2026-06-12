#!/bin/sh
PATH=/sbin:/usr/sbin:/bin:/usr/bin

case "$1" in
    pre)
        ;;
    post)
        # Force NetworkManager to re-establish connectivity after wake
        nmcli networking off
        nmcli networking on

        # Wait up to 15 seconds for full connectivity
        i=0
        while [ $i -lt 15 ]; do
            nmcli networking connectivity | grep -q "full" && break
            sleep 1
            i=$((i + 1))
        done

        # Add any services that need restarting after wake here:
        # systemctl restart your-service.service
    ;;
esac

exit 0
