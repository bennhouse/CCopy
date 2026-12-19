# CCopy

Il nome sta per "carbon copy", copia carbone. Prima si chiamava Spare: i backup fatti allora vengono riconosciuti, e al primo nuovo backup la cartella `Backup Spare` diventa `Backup CCopy`.

Piccola app per Mac che copia su richiesta le cartelle scelte, per esempio un vault di Obsidian.

## Uso
1. Aggiungi una cartella con "+" o trascinandola nella finestra.
2. Scegli dove tenere le copie: un altro disco, o una cartella di Google Drive.
3. Premi "Copia ora", oppure "Copia tutte" (⌘B).

Dal menu "..." di ogni cartella:
- **Scegli cosa copiare:** togli la spunta a file e sottocartelle da lasciare fuori. I file nuovi vengono copiati, se non sono in una cartella esclusa.
- **Confronta con l'originale:** rilegge per intero originale e backup e dice se sono identici. Se l'originale è cambiato dopo il backup lo dice a parte, e avvisa solo per le differenze che non si spiegano così.
- **Usa una destinazione diversa:** solo per quella cartella. Di norma tutte usano la destinazione comune.

Il backup sta in `Backup CCopy/<cartella>/<data e ora>` dentro la destinazione. È una cartella normale: per recuperare qualcosa, copialo da lì con il Finder.

## Cosa garantisce
- I tuoi file vengono solo letti, mai spostati o modificati. L'unica eccezione sono i file interni di Git, se la compattazione è attiva (vedi sotto).
- Ogni volta tutti i file vengono riletti e confrontati per contenuto. Date e dimensioni non bastano mai per dire che un file è uguale, quindi passano anche le modifiche nascoste.
- Se un file cambia durante la copia, viene ricopiato.
- Il nuovo backup sostituisce il vecchio solo quando è completo e verificato. Se si interrompe, resta il vecchio.
- Se un file non si può leggere, il backup è segnato "(incompleto)" e non sostituisce quello buono. Nel cloud, dove l'aggiornamento avviene sul posto, di quel file resta l'ultima copia buona.
- Se la cartella ha perso più di metà dei file, CCopy chiede conferma prima di sostituire.
- Non tocca mai cartelle che non ha creato.

## Cronologie Git
Una cartella con una cronologia Git può contenere migliaia di piccoli file interni, lenti da caricare su Google Drive. Prima della copia CCopy li unisce in pochi file, quando sono almeno 300.
- Cambia solo la cartella `objects` dentro `.git` dell'originale. Commit, rami, tag, stash e oggetti non più raggiungibili restano.
- Usa `git repack` senza `-a`, rilegge il nuovo file con `git verify-pack`, e solo dopo toglie i doppioni con `git prune-packed`.
- Vale anche per sottomoduli e repository annidati. Se `.git` è un file che rimanda fuori dalla cartella copiata, quella cronologia non viene toccata.
- Salta i repository con un'operazione in corso (commit, rebase, merge), quelli esclusi anche in parte dal backup e quelli che condividono oggetti con altri.
- Se Git manca o dà un errore il backup prosegue, e nella riga compare "Git non compattato": il motivo si legge fermando il puntatore sulla riga.
- Si attiva o disattiva per ogni cartella da "Scegli cosa copiare".

## Google Drive
- CCopy usa la cartella di Google Drive sul Mac e chiede a macOS, per ogni file, se il caricamento è finito. Scrive "caricato su Drive" solo quando lo sono tutti, in due controlli di fila.
- Carica solo i file il cui contenuto è cambiato.
- Puoi chiudere CCopy durante il caricamento: continua Google Drive, e alla riapertura il controllo riprende. Google Drive deve restare aperto.
- Un file singolo conta come caricato solo alla fine: con un file molto grande la barra resta ferma a lungo.

## Limiti
- Non esiste una storia: c'è un solo backup per cartella. Un file rovinato e poi copiato sostituisce quello buono. Su Google Drive restano per un po' cestino e versioni precedenti.
- Le modifiche non ancora salvate in un'altra app non si possono copiare.
- Una copia sullo stesso disco protegge dagli errori, non da un guasto del disco.
- Su un altro disco serve spazio per due copie, perché la vecchia resta finché la nuova non è pronta.
- Le liste di controllo degli accessi (ACL) non vengono copiate. I dischi FAT32 non conservano i permessi e non accettano file da 4 GB in su.
- Su un disco FAT32 Git può segnare i file come modificati perché il disco non conserva i permessi: il contenuto è identico, e `git config core.fileMode false` in quella copia toglie la segnalazione.
- I file di servizio di macOS (`.DS_Store` e i `._` che accompagnano altri file) non vengono copiati. Sui dischi FAT32 ed exFAT si perdono quindi etichette del Finder e altri attributi. Restano solo i `._` con dati veri, come quelli di vecchi font e alias.
- Non parte da sola: i backup si fanno quando li chiedi.

## Sviluppo
- `scripts/build-app.sh` compila, firma, installa in `/Applications` e avvia. Con `NO_INSTALL=1` crea solo `build/CCopy.app`.
- `swift run -c release -Xswiftc -enable-testing ccopytest [destinazione]` prova il motore su cartelle temporanee.
- `CCOPY_SUPPORT`, `CCOPY_SNAPSHOT`, `CCOPY_RUN`, `CCOPY_CHOOSE`, `CCOPY_CHECK` e `CCOPY_DARK` servono per le prove visive (vedi `App.swift`).
