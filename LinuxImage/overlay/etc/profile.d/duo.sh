export TERM=xterm-256color HOME=/root
PS1='\[\e[31m\]duo\[\e[0m\] \w \$ '
alias ll='ls -la'
[ -f /run/motd-shown ] || { cat /etc/motd; touch /run/motd-shown; }
cd "$HOME"
