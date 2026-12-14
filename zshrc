# Enable Powerlevel10k instant prompt. Should stay close to the top of ~/.zshrc.
# Initialization code that may require console input (password prompts, [y/n]
# confirmations, etc.) must go above this block; everything else may go below.
if [[ -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
  source "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh"
fi

source /usr/share/cachyos-zsh-config/cachyos-config.zsh

# To customize prompt, run `p10k configure` or edit ~/.p10k.zsh.
[[ ! -f ~/.p10k.zsh ]] || source ~/.p10k.zsh

# Epikrízis Generátor gyorsfrissítés a szerveren (saját sablonok védelmével)
neuro() {
    local latest_zip=(~/Downloads/epikrizis-generator*.zip(Nom[1]) ~/Letöltések/epikrizis-generator*.zip(Nom[1]))
    if [[ -z "${latest_zip[1]}" ]]; then
        echo "❌ Nem található epikrizis-generator*.zip a Downloads vagy Letöltések mappában!"
        return 1
    fi
    echo "📦 Feltöltés és frissítés: ${latest_zip[1]:t} ..."
    scp "${latest_zip[1]}" nuc@192.168.1.90:/tmp/epi_update.zip && \
    ssh nuc@192.168.1.90 "unzip -o /tmp/epi_update.zip -x 'templates/*' '.env' -d ~/docker/epicrisis && rm /tmp/epi_update.zip && cd ~/docker/epicrisis && docker compose up -d --build" && \
    echo "✅ Sikeres frissítés és konténer-újraindítás (sablonok érintetlenek)!"
}
