Bizim Dunyamiz - Mini WebSocket Oda Relay Sunucusu
==================================================

1) Yerel PC'de test etmek icin:
   cd multiplayer_relay
   npm install
   npm start
   -> Oyun icinde sunucu adresi: ws://localhost:8765  |  Oda Kodu: ESK26

2) Farkli evlerden / telefondan (Render veya Railway ile ucretsiz) oynamak icin:
   - Bu multiplayer_relay klasorunu GitHub'a yukleyip Render.com veya Railway.app'te
     "Web Service" (Start Command: npm start) olarak yayinlayin.
   - Size verilen adresi oyunun "Birlikte Oyna" ekranina wss://... seklinde yazin
     (ornek: wss://bizim-dunyamiz-relay.onrender.com) ve ayni Oda Kodu (ESK26) ile baglanin.
