# Changelog

## Non rilasciata
- Spare diventa CCopy, da "carbon copy". Nuova icona: fogli di carta carbone su carta. Elenco e backup già fatti restano validi.
- Le cronologie Git con almeno 300 oggetti sciolti vengono compattate prima della copia. Si disattiva per ogni cartella.
- "Confronta con l'originale" distingue le modifiche fatte dopo il backup dalle differenze sospette.

## 1.0
- Copia su richiesta delle cartelle scelte, una o tutte insieme, controllata byte per byte.
- L'originale viene solo letto.
- Il nuovo backup sostituisce il vecchio, solo quando è completo.
- Scelta dei file e delle sottocartelle da copiare.
- Destinazione diversa per una singola cartella, se serve.
- Confronto completo tra backup e originale.
- Google Drive: avanzamento del caricamento e conferma finale; si ricarica solo ciò che è cambiato.
- I file di servizio di macOS (`.DS_Store`, `._`) restano fuori dalle copie.
