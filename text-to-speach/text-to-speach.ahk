#Requires AutoHotkey v2.0
#SingleInstance Force

; Голоса ищутся по части названия. Доступные:
;   американский: "David Desktop" (муж.), "Zira Desktop" (жен.), "Mark" (муж.)
;   британский:   "George" (муж.), "Susan" (жен.), "Hazel" (жен.)
Global VOICE_US := "Zira Desktop"
Global VOICE_GB := "Susan"

Global oVoice := ComObject("SAPI.SpVoice")
Global speaking := false

; Ищет голос среди обычных голосов SAPI и голосов OneCore
; (те, что ставятся через «Параметры → Время и язык → Речь»)
FindVoice(name) {
    static cache := Map()
    if cache.Has(name)
        return cache[name]
    for t in oVoice.GetVoices()
        if InStr(t.GetDescription(), name)
            return cache[name] := t
    cat := ComObject("SAPI.SpObjectTokenCategory")
    cat.SetId("HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Speech_OneCore\Voices", false)
    for t in cat.EnumerateTokens()
        if InStr(t.GetDescription(), name)
            return cache[name] := t
    throw Error("Голос не найден: " name)
}

speak(phrase, voiceName, rate := -2.5, vol := 100) {
    global speaking
    speaking := true
    oVoice.Volume := vol, oVoice.Rate := rate
    oVoice.Voice := FindVoice(voiceName)
    oVoice.WaitUntilDone(True)
    oVoice.Speak(phrase, 1)
    SetTimer CheckSpeaking, 100 ; Запускаем таймер для проверки, закончил ли говорить
}

CheckSpeaking() {
    global speaking
    if (oVoice.Status.RunningState = 1) {
        speaking := false
        SetTimer CheckSpeaking, 0 ; Выключаем таймер после завершения речи
    }
}


; Задняя боковая кнопка мыши — американский английский,
; передняя — британский. Повторное нажатие любой из них останавливает речь.
XButton1::SpeakSelection(VOICE_US)
XButton2::SpeakSelection(VOICE_GB)

SpeakSelection(voiceName) {
    global speaking
    if (speaking) {
        speaking := false
        oVoice.Skip("Sentence", 2147483647)
        return
    }
    prevTopId := ClipHistory.TopId()
    A_Clipboard := ""
    Send "^c"
    if ClipWait(0.1)
    {
        text := A_Clipboard
        speak(text, voiceName)
        ; Убираем скопированный текст из журнала буфера обмена (Win+V)
        SetTimer(() => ClipHistory.Forget(text, prevTopId), -1)
    }
}

; Журнал буфера обмена Windows (Win+V) через WinRT API
; Windows.ApplicationModel.DataTransfer.Clipboard
class ClipHistory {
    static statics := 0

    static Init() {
        if this.statics
            return true
        cls := "Windows.ApplicationModel.DataTransfer.Clipboard"
        hs := 0
        try {
            DllCall("combase\WindowsCreateString", "WStr", cls, "UInt", StrLen(cls), "Ptr*", &hs, "HRESULT")
            iid := Buffer(16)
            ; IClipboardStatics2
            DllCall("ole32\CLSIDFromString", "WStr", "{D2AC1B6A-D29F-554B-B303-F0452345FE02}", "Ptr", iid, "HRESULT")
            DllCall("combase\RoGetActivationFactory", "Ptr", hs, "Ptr", iid, "Ptr*", &f := 0, "HRESULT")
            this.statics := f
        } catch {
            return false
        } finally {
            if hs
                DllCall("combase\WindowsDeleteString", "Ptr", hs)
        }
        return true
    }

    static IsEnabled() {
        if !this.Init()
            return false
        ComCall(10, this.statics, "UChar*", &enabled := 0)  ; IsHistoryEnabled
        return enabled
    }

    ; Id самой свежей записи журнала ("" если журнал пуст или выключен)
    static TopId() {
        try {
            if !this.IsEnabled()
                return ""
            if !item := this.Top()
                return ""
            try return this.ItemId(item)
            finally ObjRelease(item)
        }
        return ""
    }

    ; Ждёт, пока скопированный текст появится в журнале, и удаляет эту запись
    static Forget(text, prevTopId, timeoutMs := 1500) {
        try {
            if !this.IsEnabled()
                return
        } catch {
            return
        }
        want := StrReplace(text, "`r`n", "`n")
        start := A_TickCount
        while A_TickCount - start < timeoutMs {
            try {
                if item := this.Top() {
                    try {
                        if this.ItemId(item) != prevTopId
                            && StrReplace(this.ItemText(item), "`r`n", "`n") == want {
                            ComCall(8, this.statics, "Ptr", item, "UChar*", &ok := 0)  ; DeleteItemFromHistory
                            return
                        }
                    } finally {
                        ObjRelease(item)
                    }
                }
            }
            Sleep 50
        }
    }

    ; Самая свежая запись журнала (IClipboardHistoryItem) или 0
    static Top() {
        ComCall(6, this.statics, "Ptr*", &op := 0)  ; GetHistoryItemsAsync
        res := this.Await(op)
        try {
            ComCall(6, res, "Int*", &status := 0)  ; Status: 0 = Success
            if status != 0
                return 0
            ComCall(7, res, "Ptr*", &items := 0)  ; Items (IVectorView)
        } finally {
            ObjRelease(res)
        }
        try {
            ComCall(7, items, "UInt*", &size := 0)  ; Size
            if !size
                return 0
            ComCall(6, items, "UInt", 0, "Ptr*", &item := 0)  ; GetAt(0)
            return item
        } finally {
            ObjRelease(items)
        }
    }

    static ItemId(item) {
        ComCall(6, item, "Ptr*", &h := 0)  ; Id
        return this.TakeHString(h)
    }

    static ItemText(item) {
        ComCall(8, item, "Ptr*", &view := 0)  ; Content (DataPackageView)
        try {
            ComCall(12, view, "Ptr*", &op := 0)  ; GetTextAsync()
            return this.TakeHString(this.Await(op))
        } catch {
            return ""  ; запись не текстовая
        } finally {
            ObjRelease(view)
        }
    }

    ; Ждёт IAsyncOperation<T> и возвращает результат (указатель или HSTRING)
    static Await(op, timeoutMs := 2000) {
        try {
            info := ComObjQuery(op, "{00000036-0000-0000-C000-000000000046}")  ; IAsyncInfo
            start := A_TickCount
            loop {
                ComCall(7, info, "Int*", &status := 0)  ; Status: 0 Started, 1 Completed
                if status != 0
                    break
                if A_TickCount - start > timeoutMs
                    throw Error("WinRT async timeout")
                Sleep 10
            }
            if status != 1
                throw Error("WinRT async status " status)
            ComCall(8, op, "Ptr*", &result := 0)  ; GetResults
            return result
        } finally {
            ObjRelease(op)
        }
    }

    static TakeHString(h) {
        if !h
            return ""
        p := DllCall("combase\WindowsGetStringRawBuffer", "Ptr", h, "UInt*", &len := 0, "Ptr")
        s := StrGet(p, len, "UTF-16")
        DllCall("combase\WindowsDeleteString", "Ptr", h)
        return s
    }
}
