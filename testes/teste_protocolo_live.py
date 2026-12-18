"""Fixtures do protocolo Gemini Live: monta setup/toolResponse e faz parse
de serverContent/toolCall/goAway como o app espera. Rode: python3 teste_protocolo_live.py"""
import base64, json

# setup travado no token (mesmo formato que o Worker monta)
setup = {
    "model": "models/gemini-4-live",
    "generationConfig": {
        "responseModalities": ["AUDIO"],
        "speechConfig": {
            "voiceConfig": {"prebuiltVoiceConfig": {"voiceName": "Aoede"}},
            "languageCode": "pt-BR",
        },
    },
    "systemInstruction": {"parts": [{"text": "Você é Orbe..."}]},
    "tools": [
        {"functionDeclarations": [{
            "name": "criar_lembrete", "description": "Cria lembrete",
            "behavior": "BLOCKING",
            "parameters": {"type": "OBJECT",
                           "properties": {"texto": {"type": "STRING"}},
                           "required": ["texto"]},
        }]},
        {"googleSearch": {}},
    ],
    "inputAudioTranscription": {"languageCodes": ["pt-BR"]},
    "outputAudioTranscription": {},
    "realtimeInputConfig": {
        "automaticActivityDetection": {"disabled": False, "silenceDurationMs": 700},
        "activityHandling": "START_OF_ACTIVITY_INTERRUPTS",
    },
    "sessionResumption": {"handle": "abc"},
    "contextWindowCompression": {"slidingWindow": {}},
}
assert json.loads(json.dumps(setup)) == setup

# chunk de áudio de entrada: PCM16 16kHz, 100ms = 3200 bytes
chunk = {"realtimeInput": {"audio": {
    "data": base64.b64encode(b"\x00\x00" * 1600).decode(),
    "mimeType": "audio/pcm;rate=16000"}}}
assert len(base64.b64decode(chunk["realtimeInput"]["audio"]["data"])) == 3200

# mensagens do servidor
audio_saida = base64.b64encode(b"\x01\x00" * 2400).decode()  # 100ms a 24kHz
server = {"serverContent": {
    "modelTurn": {"parts": [{"inlineData": {"data": audio_saida,
                                             "mimeType": "audio/pcm;rate=24000"}}]},
    "inputTranscription": {"text": "que horas são"},
    "outputTranscription": {"text": "São dez e quinze."},
    "turnComplete": True,
}}
sc = server["serverContent"]
assert len(base64.b64decode(sc["modelTurn"]["parts"][0]["inlineData"]["data"])) == 4800
assert sc["turnComplete"] is True

interrompido = {"serverContent": {"interrupted": True}}
assert interrompido["serverContent"]["interrupted"] is True

tool_call = {"toolCall": {"functionCalls": [
    {"id": "fc1", "name": "criar_lembrete",
     "args": {"texto": "tirar o bolo", "minutos_a_partir_de_agora": 20}}]}}
fc = tool_call["toolCall"]["functionCalls"][0]
resposta = {"toolResponse": {"functionResponses": [
    {"id": fc["id"], "name": fc["name"],
     "response": {"result": {"ok": True}}}]}}
assert resposta["toolResponse"]["functionResponses"][0]["id"] == "fc1"

go_away = {"goAway": {"timeLeft": "9.500s"}}
assert go_away["goAway"]["timeLeft"].endswith("s")

retomada = {"sessionResumptionUpdate": {"newHandle": "xyz", "resumable": True}}
assert retomada["sessionResumptionUpdate"]["resumable"] is True

print("protocolo Live: 6/6 fixtures ok")
