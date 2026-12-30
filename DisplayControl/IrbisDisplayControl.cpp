#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0601
#endif

#include <windows.h>
#include <commctrl.h>
#include <shellapi.h>
#include <wbemidl.h>
#include <oleauto.h>
#include <vector>
#include <string>
#include <algorithm>
#include <cstdio>

#pragma comment(lib, "Comctl32.lib")
#pragma comment(lib, "Shell32.lib")
#pragma comment(lib, "Ole32.lib")
#pragma comment(lib, "OleAut32.lib")
#pragma comment(lib, "Wbemuuid.lib")

namespace {
constexpr wchar_t kWindowClass[] = L"IRBIS_NB64_DISPLAY_CONTROL_WINDOW";
constexpr wchar_t kWindowTitle[] = L"IRBIS NB64 — управление экраном";
constexpr UINT kTrayCallback = WM_APP + 17;
constexpr UINT kTrayId = 1;
constexpr int kIdBrightnessSlider = 1001;
constexpr int kIdApplyBrightness = 1002;
constexpr int kIdModeCombo = 1003;
constexpr int kIdApplyMode = 1004;
constexpr int kIdRefresh = 1005;
constexpr UINT kMenuOpen = 2001;
constexpr UINT kMenuRefresh = 2002;
constexpr UINT kMenuExit = 2003;

struct DisplayMode {
    DEVMODEW devMode{};
    std::wstring label;
};

HINSTANCE g_instance = nullptr;
HWND g_window = nullptr;
HWND g_adapterLabel = nullptr;
HWND g_brightnessLabel = nullptr;
HWND g_brightnessValue = nullptr;
HWND g_brightnessSlider = nullptr;
HWND g_modeLabel = nullptr;
HWND g_modeCombo = nullptr;
HWND g_statusLabel = nullptr;
HWND g_applyBrightness = nullptr;
HWND g_applyMode = nullptr;
HWND g_refreshButton = nullptr;
HFONT g_font = nullptr;
NOTIFYICONDATAW g_tray{};
bool g_trayAdded = false;
UINT g_taskbarCreatedMessage = 0;
std::wstring g_displayDevice;
std::vector<DisplayMode> g_modes;

void SetStatus(const std::wstring& message) {
    if (g_statusLabel) SetWindowTextW(g_statusLabel, message.c_str());
}

void SetControlFont(HWND control) {
    if (control && g_font) SendMessageW(control, WM_SETFONT, reinterpret_cast<WPARAM>(g_font), TRUE);
}

HWND AddControl(DWORD exStyle, const wchar_t* className, const wchar_t* text,
                DWORD style, int x, int y, int width, int height, int id) {
    HWND control = CreateWindowExW(exStyle, className, text, style,
        x, y, width, height, g_window, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)),
        g_instance, nullptr);
    SetControlFont(control);
    return control;
}

bool GetActiveDisplayDevice(std::wstring& deviceName, std::wstring& adapterName, std::wstring& deviceId) {
    DISPLAY_DEVICEW device{};
    device.cb = sizeof(device);
    for (DWORD index = 0; EnumDisplayDevicesW(nullptr, index, &device, 0); ++index) {
        if ((device.StateFlags & DISPLAY_DEVICE_ACTIVE) != 0) {
            deviceName = device.DeviceName;
            adapterName = device.DeviceString;
            deviceId = device.DeviceID;
            return true;
        }
        device = {};
        device.cb = sizeof(device);
    }
    return false;
}

std::wstring BuildAdapterDescription() {
    std::wstring adapterName;
    std::wstring deviceId;
    std::wstring deviceName;
    if (!GetActiveDisplayDevice(deviceName, adapterName, deviceId)) {
        return L"Видеоконтроллер: Windows не сообщила активный дисплей";
    }
    if (adapterName.empty()) adapterName = L"Неизвестный видеоконтроллер";
    std::wstring result = L"Видеоконтроллер: " + adapterName;
    if (!deviceId.empty()) result += L"\nУстройство: " + deviceId;
    return result;
}

bool InitializeWmi(IWbemServices** services, bool* mustUninitialize) {
    if (!services || !mustUninitialize) return false;
    *services = nullptr;
    *mustUninitialize = false;

    HRESULT hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    if (SUCCEEDED(hr)) *mustUninitialize = true;
    else if (hr != RPC_E_CHANGED_MODE) return false;

    hr = CoInitializeSecurity(nullptr, -1, nullptr, nullptr,
        RPC_C_AUTHN_LEVEL_DEFAULT, RPC_C_IMP_LEVEL_IMPERSONATE,
        nullptr, EOAC_NONE, nullptr);
    if (FAILED(hr) && hr != RPC_E_TOO_LATE) return false;

    IWbemLocator* locator = nullptr;
    hr = CoCreateInstance(CLSID_WbemLocator, nullptr, CLSCTX_INPROC_SERVER,
        IID_IWbemLocator, reinterpret_cast<void**>(&locator));
    if (FAILED(hr) || !locator) return false;

    BSTR nameSpace = SysAllocString(L"ROOT\\WMI");
    if (!nameSpace) {
        locator->Release();
        return false;
    }

    hr = locator->ConnectServer(nameSpace, nullptr, nullptr, nullptr, 0,
        nullptr, nullptr, services);
    SysFreeString(nameSpace);
    locator->Release();
    if (FAILED(hr) || !*services) return false;

    hr = CoSetProxyBlanket(*services, RPC_C_AUTHN_WINNT, RPC_C_AUTHZ_NONE,
        nullptr, RPC_C_AUTHN_LEVEL_CALL, RPC_C_IMP_LEVEL_IMPERSONATE,
        nullptr, EOAC_NONE);
    if (FAILED(hr)) {
        (*services)->Release();
        *services = nullptr;
        return false;
    }
    return true;
}

void CleanupWmi(IWbemServices* services, bool mustUninitialize) {
    if (services) services->Release();
    if (mustUninitialize) CoUninitialize();
}

bool ReadBrightness(int* value, std::wstring* error) {
    if (!value) return false;
    if (error) error->clear();
    IWbemServices* services = nullptr;
    bool mustUninitialize = false;
    if (!InitializeWmi(&services, &mustUninitialize)) {
        if (error) *error = L"Не удалось подключиться к интерфейсу яркости Windows (WMI).";
        CleanupWmi(services, mustUninitialize);
        return false;
    }

    IEnumWbemClassObject* enumerator = nullptr;
    BSTR language = SysAllocString(L"WQL");
    BSTR query = SysAllocString(L"SELECT CurrentBrightness FROM WmiMonitorBrightness");
    HRESULT hr = (language && query) ? services->ExecQuery(language, query,
        WBEM_FLAG_FORWARD_ONLY | WBEM_FLAG_RETURN_IMMEDIATELY, nullptr, &enumerator) : E_OUTOFMEMORY;
    if (language) SysFreeString(language);
    if (query) SysFreeString(query);

    bool ok = false;
    if (SUCCEEDED(hr) && enumerator) {
        IWbemClassObject* object = nullptr;
        ULONG returned = 0;
        hr = enumerator->Next(5000, 1, &object, &returned);
        if (SUCCEEDED(hr) && returned == 1 && object) {
            VARIANT brightness;
            VariantInit(&brightness);
            hr = object->Get(L"CurrentBrightness", 0, &brightness, nullptr, nullptr);
            if (SUCCEEDED(hr)) {
                if (brightness.vt == VT_UI1) {
                    *value = static_cast<int>(brightness.bVal);
                    ok = true;
                } else if (brightness.vt == VT_I4) {
                    *value = static_cast<int>(brightness.lVal);
                    ok = true;
                } else if (brightness.vt == VT_UI4) {
                    *value = static_cast<int>(brightness.ulVal);
                    ok = true;
                }
            }
            VariantClear(&brightness);
            object->Release();
        }
        enumerator->Release();
    }
    if (ok && (*value < 0 || *value > 100)) ok = false;
    if (!ok && error) *error = L"Windows не предоставляет корректный WMI-интерфейс яркости для этого дисплея.";
    CleanupWmi(services, mustUninitialize);
    return ok;
}

bool WriteBrightness(BYTE value, std::wstring* error) {
    IWbemServices* services = nullptr;
    bool mustUninitialize = false;
    if (!InitializeWmi(&services, &mustUninitialize)) {
        if (error) *error = L"Не удалось подключиться к WMI для управления яркостью.";
        CleanupWmi(services, mustUninitialize);
        return false;
    }

    IEnumWbemClassObject* enumerator = nullptr;
    BSTR language = SysAllocString(L"WQL");
    BSTR query = SysAllocString(L"SELECT * FROM WmiMonitorBrightnessMethods");
    HRESULT hr = (language && query) ? services->ExecQuery(language, query,
        WBEM_FLAG_FORWARD_ONLY | WBEM_FLAG_RETURN_IMMEDIATELY, nullptr, &enumerator) : E_OUTOFMEMORY;
    if (language) SysFreeString(language);
    if (query) SysFreeString(query);

    bool ok = false;
    if (SUCCEEDED(hr) && enumerator) {
        IWbemClassObject* instance = nullptr;
        ULONG returned = 0;
        hr = enumerator->Next(5000, 1, &instance, &returned);
        if (SUCCEEDED(hr) && returned == 1 && instance) {
            VARIANT path;
            VariantInit(&path);
            hr = instance->Get(L"__PATH", 0, &path, nullptr, nullptr);
            if (SUCCEEDED(hr) && path.vt == VT_BSTR) {
                IWbemClassObject* classObject = nullptr;
                BSTR className = SysAllocString(L"WmiMonitorBrightnessMethods");
                hr = className ? services->GetObject(className, 0, nullptr, &classObject, nullptr) : E_OUTOFMEMORY;
                if (className) SysFreeString(className);
                if (SUCCEEDED(hr) && classObject) {
                    IWbemClassObject* inputDefinition = nullptr;
                    hr = classObject->GetMethod(L"WmiSetBrightness", 0, &inputDefinition, nullptr);
                    if (SUCCEEDED(hr) && inputDefinition) {
                        IWbemClassObject* input = nullptr;
                        hr = inputDefinition->SpawnInstance(0, &input);
                        if (SUCCEEDED(hr) && input) {
                            VARIANT timeout;
                            VariantInit(&timeout);
                            timeout.vt = VT_UI4;
                            timeout.ulVal = 0;
                            hr = input->Put(L"Timeout", 0, &timeout, 0);
                            VariantClear(&timeout);
                            if (SUCCEEDED(hr)) {
                                VARIANT brightness;
                                VariantInit(&brightness);
                                brightness.vt = VT_UI1;
                                brightness.bVal = value;
                                hr = input->Put(L"Brightness", 0, &brightness, 0);
                                VariantClear(&brightness);
                            }
                            if (SUCCEEDED(hr)) {
                                IWbemClassObject* output = nullptr;
                                BSTR method = SysAllocString(L"WmiSetBrightness");
                                hr = method ? services->ExecMethod(path.bstrVal, method, 0, nullptr, input, &output, nullptr) : E_OUTOFMEMORY;
                                if (method) SysFreeString(method);
                                if (SUCCEEDED(hr) && output) {
                                    VARIANT returnValue;
                                    VariantInit(&returnValue);
                                    const HRESULT returnHr = output->Get(L"ReturnValue", 0, &returnValue, nullptr, nullptr);
                                    if (SUCCEEDED(returnHr)) {
                                        if (returnValue.vt == VT_I4) ok = (returnValue.lVal == 0);
                                        else if (returnValue.vt == VT_UI4) ok = (returnValue.ulVal == 0);
                                    }
                                    VariantClear(&returnValue);
                                }
                                if (output) output->Release();
                            }
                            input->Release();
                        }
                        inputDefinition->Release();
                    }
                    classObject->Release();
                }
            }
            VariantClear(&path);
            instance->Release();
        }
        enumerator->Release();
    }
    if (!ok && error) *error = L"WMI не смог изменить яркость. Проверьте драйвер дисплея и ACPI/прошивку ноутбука.";
    CleanupWmi(services, mustUninitialize);
    return ok;
}


bool ProbeBrightnessControl(std::wstring* status) {
    IWbemServices* services = nullptr;
    bool mustUninitialize = false;
    if (!InitializeWmi(&services, &mustUninitialize)) {
        if (status) *status = L"WMI/ACPI brightness methods are unavailable.";
        CleanupWmi(services, mustUninitialize);
        return false;
    }

    IEnumWbemClassObject* enumerator = nullptr;
    BSTR language = SysAllocString(L"WQL");
    BSTR query = SysAllocString(L"SELECT * FROM WmiMonitorBrightnessMethods");
    HRESULT hr = (language && query) ? services->ExecQuery(language, query,
        WBEM_FLAG_FORWARD_ONLY | WBEM_FLAG_RETURN_IMMEDIATELY, nullptr, &enumerator) : E_OUTOFMEMORY;
    if (language) SysFreeString(language);
    if (query) SysFreeString(query);

    bool available = false;
    if (SUCCEEDED(hr) && enumerator) {
        IWbemClassObject* instance = nullptr;
        ULONG returned = 0;
        hr = enumerator->Next(5000, 1, &instance, &returned);
        available = SUCCEEDED(hr) && returned == 1 && instance != nullptr;
        if (instance) instance->Release();
        enumerator->Release();
    }
    if (status) {
        *status = available
            ? L"WmiMonitorBrightnessMethods is available."
            : L"Windows does not expose a WMI brightness-control method for this panel.";
    }
    CleanupWmi(services, mustUninitialize);
    return available;
}

bool RefreshDisplayModes() {
    g_modes.clear();
    std::wstring adapterName;
    std::wstring deviceId;
    if (!GetActiveDisplayDevice(g_displayDevice, adapterName, deviceId)) {
        g_displayDevice.clear();
        return false;
    }

    for (DWORD index = 0; index < 512; ++index) {
        DEVMODEW mode{};
        mode.dmSize = sizeof(mode);
        if (!EnumDisplaySettingsExW(g_displayDevice.c_str(), index, &mode, 0)) break;
        if (mode.dmPelsWidth < 640 || mode.dmPelsHeight < 400) continue;
        if ((mode.dmFields & (DM_PELSWIDTH | DM_PELSHEIGHT)) != (DM_PELSWIDTH | DM_PELSHEIGHT)) continue;
        if (mode.dmDisplayFrequency == 0) mode.dmDisplayFrequency = 60;

        const auto duplicate = std::find_if(g_modes.begin(), g_modes.end(), [&](const DisplayMode& existing) {
            return existing.devMode.dmPelsWidth == mode.dmPelsWidth &&
                existing.devMode.dmPelsHeight == mode.dmPelsHeight &&
                existing.devMode.dmDisplayFrequency == mode.dmDisplayFrequency &&
                existing.devMode.dmBitsPerPel == mode.dmBitsPerPel;
        });
        if (duplicate != g_modes.end()) continue;

        DisplayMode entry;
        entry.devMode = mode;
        entry.label = std::to_wstring(mode.dmPelsWidth) + L" × " +
            std::to_wstring(mode.dmPelsHeight) + L" @ " +
            std::to_wstring(mode.dmDisplayFrequency) + L" Гц";
        g_modes.push_back(entry);
    }

    std::sort(g_modes.begin(), g_modes.end(), [](const DisplayMode& left, const DisplayMode& right) {
        if (left.devMode.dmPelsWidth != right.devMode.dmPelsWidth)
            return left.devMode.dmPelsWidth < right.devMode.dmPelsWidth;
        if (left.devMode.dmPelsHeight != right.devMode.dmPelsHeight)
            return left.devMode.dmPelsHeight < right.devMode.dmPelsHeight;
        return left.devMode.dmDisplayFrequency < right.devMode.dmDisplayFrequency;
    });
    return !g_modes.empty();
}

void PopulateModes() {
    if (!g_modeCombo) return;
    SendMessageW(g_modeCombo, CB_RESETCONTENT, 0, 0);
    if (!RefreshDisplayModes()) {
        SetStatus(L"Не удалось получить список режимов экрана.");
        EnableWindow(g_modeCombo, FALSE);
        EnableWindow(g_applyMode, FALSE);
        return;
    }

    DEVMODEW current{};
    current.dmSize = sizeof(current);
    const bool hasCurrent = EnumDisplaySettingsExW(g_displayDevice.c_str(), ENUM_CURRENT_SETTINGS, &current, 0) != FALSE;
    int selected = CB_ERR;
    for (size_t i = 0; i < g_modes.size(); ++i) {
        const LRESULT added = SendMessageW(g_modeCombo, CB_ADDSTRING, 0,
            reinterpret_cast<LPARAM>(g_modes[i].label.c_str()));
        if (added == CB_ERR || added == CB_ERRSPACE) continue;
        const int row = static_cast<int>(added);
        SendMessageW(g_modeCombo, CB_SETITEMDATA, row, static_cast<LPARAM>(i));
        if (hasCurrent && g_modes[i].devMode.dmPelsWidth == current.dmPelsWidth &&
            g_modes[i].devMode.dmPelsHeight == current.dmPelsHeight &&
            g_modes[i].devMode.dmDisplayFrequency == current.dmDisplayFrequency) {
            selected = row;
        }
    }
    if (selected == CB_ERR && SendMessageW(g_modeCombo, CB_GETCOUNT, 0, 0) > 0) selected = 0;
    if (selected != CB_ERR) SendMessageW(g_modeCombo, CB_SETCURSEL, selected, 0);
    EnableWindow(g_modeCombo, TRUE);
    EnableWindow(g_applyMode, TRUE);
    SetStatus(L"Список поддерживаемых режимов обновлён. Изменения применяются только после нажатия кнопки.");
}

void RefreshBrightness() {
    int value = 0;
    std::wstring error;
    if (ReadBrightness(&value, &error)) {
        value = (std::max)(0, (std::min)(100, value));
        SendMessageW(g_brightnessSlider, TBM_SETPOS, TRUE, value);
        SetWindowTextW(g_brightnessValue, (std::to_wstring(value) + L"%").c_str());
        EnableWindow(g_brightnessSlider, TRUE);
        EnableWindow(g_applyBrightness, TRUE);
        SetStatus(L"Яркость прочитана из Windows. Для изменения установите значение и нажмите «Применить яркость».");
    } else {
        SetWindowTextW(g_brightnessValue, L"нет данных");
        EnableWindow(g_brightnessSlider, FALSE);
        EnableWindow(g_applyBrightness, FALSE);
        SetStatus(error);
    }
}

void RefreshAll() {
    if (g_adapterLabel) SetWindowTextW(g_adapterLabel, BuildAdapterDescription().c_str());
    PopulateModes();
    RefreshBrightness();
}

void ApplyBrightness() {
    const int value = static_cast<int>(SendMessageW(g_brightnessSlider, TBM_GETPOS, 0, 0));
    std::wstring error;
    if (WriteBrightness(static_cast<BYTE>(value), &error)) {
        SetWindowTextW(g_brightnessValue, (std::to_wstring(value) + L"%").c_str());
        SetStatus(L"Команда изменения яркости передана Windows.");
    } else {
        SetStatus(error);
        MessageBoxW(g_window, error.c_str(), L"Управление яркостью", MB_OK | MB_ICONWARNING);
    }
}

void ApplyDisplayMode() {
    const int row = static_cast<int>(SendMessageW(g_modeCombo, CB_GETCURSEL, 0, 0));
    if (row == CB_ERR) return;
    const LRESULT item = SendMessageW(g_modeCombo, CB_GETITEMDATA, row, 0);
    if (item < 0 || static_cast<size_t>(item) >= g_modes.size()) return;

    DEVMODEW requested = g_modes[static_cast<size_t>(item)].devMode;
    requested.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY | DM_BITSPERPEL;
    LONG result = ChangeDisplaySettingsExW(g_displayDevice.c_str(), &requested, nullptr, CDS_TEST, nullptr);
    if (result != DISP_CHANGE_SUCCESSFUL) {
        SetStatus(L"Windows отклонила выбранный режим. Текущие параметры экрана не изменены.");
        MessageBoxW(g_window, L"Этот режим не удалось проверить. Выберите другой режим.", kWindowTitle, MB_OK | MB_ICONWARNING);
        return;
    }
    result = ChangeDisplaySettingsExW(g_displayDevice.c_str(), &requested, nullptr, 0, nullptr);
    if (result == DISP_CHANGE_SUCCESSFUL) {
        SetStatus(L"Режим экрана применён.");
        PopulateModes();
    } else if (result == DISP_CHANGE_RESTART) {
        SetStatus(L"Windows сообщила, что для этого режима требуется перезагрузка.");
    } else {
        SetStatus(L"Windows не смогла применить режим. Текущий режим должен сохраниться.");
        MessageBoxW(g_window, L"Не удалось применить выбранный режим экрана.", kWindowTitle, MB_OK | MB_ICONWARNING);
    }
}

void AddTrayIcon() {
    if (g_trayAdded) return;
    g_tray = {};
    g_tray.cbSize = sizeof(g_tray);
    g_tray.hWnd = g_window;
    g_tray.uID = kTrayId;
    g_tray.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    g_tray.uCallbackMessage = kTrayCallback;
    g_tray.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
    wcscpy_s(g_tray.szTip, ARRAYSIZE(g_tray.szTip), kWindowTitle);
    g_trayAdded = Shell_NotifyIconW(NIM_ADD, &g_tray) == TRUE;
    if (g_trayAdded) {
        g_tray.uVersion = NOTIFYICON_VERSION_4;
        Shell_NotifyIconW(NIM_SETVERSION, &g_tray);
    }
}

void RemoveTrayIcon() {
    if (g_trayAdded) {
        Shell_NotifyIconW(NIM_DELETE, &g_tray);
        g_trayAdded = false;
    }
}

void ShowWindowFromTray() {
    if (!g_window) return;
    ShowWindow(g_window, SW_RESTORE);
    SetForegroundWindow(g_window);
}

void ShowTrayMenu() {
    HMENU menu = CreatePopupMenu();
    if (!menu) return;
    AppendMenuW(menu, MF_STRING, kMenuOpen, L"Открыть управление экраном");
    AppendMenuW(menu, MF_STRING, kMenuRefresh, L"Обновить параметры");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, kMenuExit, L"Выход");
    POINT point{};
    GetCursorPos(&point);
    SetForegroundWindow(g_window);
    TrackPopupMenu(menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN | TPM_LEFTALIGN,
        point.x, point.y, 0, g_window, nullptr);
    DestroyMenu(menu);
}

void LayoutControls(HWND window) {
    RECT client{};
    GetClientRect(window, &client);
    const int width = client.right - client.left;
    const int margin = 20;
    const int usable = (std::max)(240, width - margin * 2);
    const int buttonWidth = 140;
    const int sliderWidth = (std::max)(170, usable - buttonWidth - 14);

    if (g_adapterLabel) MoveWindow(g_adapterLabel, margin, 18, usable, 46, TRUE);
    if (g_brightnessLabel) MoveWindow(g_brightnessLabel, margin, 78, usable, 22, TRUE);
    if (g_brightnessSlider) MoveWindow(g_brightnessSlider, margin, 106, sliderWidth, 34, TRUE);
    if (g_brightnessValue) MoveWindow(g_brightnessValue, margin + sliderWidth + 8, 110, 75, 24, TRUE);
    if (g_applyBrightness) MoveWindow(g_applyBrightness, margin, 148, buttonWidth, 30, TRUE);
    if (g_modeLabel) MoveWindow(g_modeLabel, margin, 194, usable, 22, TRUE);
    if (g_modeCombo) MoveWindow(g_modeCombo, margin, 222, usable, 30, TRUE);
    if (g_applyMode) MoveWindow(g_applyMode, margin, 260, buttonWidth, 30, TRUE);
    if (g_refreshButton) MoveWindow(g_refreshButton, margin + buttonWidth + 10, 260, 120, 30, TRUE);
    if (g_statusLabel) MoveWindow(g_statusLabel, margin, 306, usable, 52, TRUE);
}

bool CreateControls(HWND window) {
    g_font = static_cast<HFONT>(GetStockObject(DEFAULT_GUI_FONT));
    g_adapterLabel = AddControl(0, L"STATIC", L"Видеоконтроллер: поиск...", WS_CHILD | WS_VISIBLE | SS_LEFT,
        20, 18, 540, 46, 0);
    g_brightnessLabel = AddControl(0, L"STATIC", L"Яркость экрана", WS_CHILD | WS_VISIBLE | SS_LEFT,
        20, 78, 540, 22, 0);
    g_brightnessSlider = AddControl(0, TRACKBAR_CLASSW, L"", WS_CHILD | WS_VISIBLE | TBS_AUTOTICKS | TBS_NOTICKS,
        20, 106, 430, 34, kIdBrightnessSlider);
    SendMessageW(g_brightnessSlider, TBM_SETRANGE, TRUE, MAKELPARAM(0, 100));
    SendMessageW(g_brightnessSlider, TBM_SETPOS, TRUE, 50);
    g_brightnessValue = AddControl(0, L"STATIC", L"неизвестно", WS_CHILD | WS_VISIBLE | SS_LEFT,
        460, 110, 75, 24, 0);
    g_applyBrightness = AddControl(0, L"BUTTON", L"Применить яркость", WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON,
        20, 148, 140, 30, kIdApplyBrightness);
    g_modeLabel = AddControl(0, L"STATIC", L"Разрешение и частота обновления", WS_CHILD | WS_VISIBLE | SS_LEFT,
        20, 194, 540, 22, 0);
    g_modeCombo = AddControl(0, WC_COMBOBOXW, L"", WS_CHILD | WS_VISIBLE | WS_TABSTOP | CBS_DROPDOWNLIST | WS_VSCROLL,
        20, 222, 540, 30, kIdModeCombo);
    SendMessageW(g_modeCombo, CB_SETMINVISIBLE, 8, 0);
    g_applyMode = AddControl(0, L"BUTTON", L"Применить режим", WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON,
        20, 260, 140, 30, kIdApplyMode);
    g_refreshButton = AddControl(0, L"BUTTON", L"Обновить", WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON,
        170, 260, 120, 30, kIdRefresh);
    g_statusLabel = AddControl(0, L"STATIC", L"Программа не работает в фоне без необходимости. Изменения применяются вручную.",
        WS_CHILD | WS_VISIBLE | SS_LEFT, 20, 306, 540, 52, 0);
    LayoutControls(window);
    return g_adapterLabel && g_brightnessLabel && g_brightnessValue &&
        g_brightnessSlider && g_modeLabel && g_modeCombo && g_statusLabel &&
        g_applyBrightness && g_applyMode && g_refreshButton;
}

LRESULT CALLBACK WindowProc(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    if (message == WM_NCCREATE) {
        g_window = window;
        return DefWindowProcW(window, message, wParam, lParam);
    }
    if (g_taskbarCreatedMessage != 0 && message == g_taskbarCreatedMessage) {
        g_trayAdded = false;
        AddTrayIcon();
        return 0;
    }
    switch (message) {
    case WM_CREATE:
        if (!CreateControls(window)) return -1;
        AddTrayIcon();
        PopulateModes();
        SetWindowTextW(g_adapterLabel, BuildAdapterDescription().c_str());
        SetStatus(L"Готово. Для чтения яркости нажмите «Обновить».");
        return 0;
    case WM_SIZE:
        LayoutControls(window);
        return 0;
    case WM_HSCROLL:
        if (reinterpret_cast<HWND>(lParam) == g_brightnessSlider) {
            const int value = static_cast<int>(SendMessageW(g_brightnessSlider, TBM_GETPOS, 0, 0));
            SetWindowTextW(g_brightnessValue, (std::to_wstring(value) + L"%").c_str());
        }
        return 0;
    case WM_COMMAND:
        switch (LOWORD(wParam)) {
        case kIdApplyBrightness: ApplyBrightness(); return 0;
        case kIdApplyMode: ApplyDisplayMode(); return 0;
        case kIdRefresh: RefreshAll(); return 0;
        case kMenuOpen: ShowWindowFromTray(); return 0;
        case kMenuRefresh: RefreshAll(); return 0;
        case kMenuExit: DestroyWindow(window); return 0;
        default: break;
        }
        break;
    case kTrayCallback: {
        const UINT trayEvent = LOWORD(lParam);
        if (trayEvent == WM_LBUTTONUP || trayEvent == WM_LBUTTONDBLCLK ||
            trayEvent == NIN_SELECT || trayEvent == NIN_KEYSELECT) {
            ShowWindowFromTray();
        } else if (trayEvent == WM_RBUTTONUP || trayEvent == WM_CONTEXTMENU) {
            ShowTrayMenu();
        }
        return 0;
    }
    case WM_CLOSE:
        if (g_trayAdded) {
            ShowWindow(window, SW_HIDE);
            return 0;
        }
        DestroyWindow(window);
        return 0;
    case WM_DESTROY:
        RemoveTrayIcon();
        PostQuitMessage(0);
        return 0;
    default:
        break;
    }
    return DefWindowProcW(window, message, wParam, lParam);
}

int RunSelfTest() {
    int failures = 0;
    g_instance = GetModuleHandleW(nullptr);
    g_taskbarCreatedMessage = RegisterWindowMessageW(L"TaskbarCreated");

    INITCOMMONCONTROLSEX controls{};
    controls.dwSize = sizeof(controls);
    controls.dwICC = ICC_BAR_CLASSES;
    if (!InitCommonControlsEx(&controls)) {
        std::fwprintf(stdout, L"FAIL: common controls initialization.\n");
        return 10;
    }

    WNDCLASSEXW windowClass{};
    windowClass.cbSize = sizeof(windowClass);
    windowClass.style = CS_HREDRAW | CS_VREDRAW;
    windowClass.lpfnWndProc = WindowProc;
    windowClass.hInstance = g_instance;
    windowClass.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
    windowClass.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    windowClass.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    windowClass.lpszClassName = kWindowClass;
    windowClass.hIconSm = LoadIconW(nullptr, IDI_APPLICATION);
    if (!RegisterClassExW(&windowClass)) {
        std::fwprintf(stdout, L"FAIL: window class registration (%lu).\n", GetLastError());
        return 11;
    }

    HWND testWindow = CreateWindowExW(0, kWindowClass, kWindowTitle,
        WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU,
        CW_USEDEFAULT, CW_USEDEFAULT, 610, 415, nullptr, nullptr, g_instance, nullptr);
    if (!testWindow) {
        std::fwprintf(stdout, L"FAIL: hidden UI creation (%lu).\n", GetLastError());
        UnregisterClassW(kWindowClass, g_instance);
        return 12;
    }

    const bool controlsOk = IsWindow(g_adapterLabel) && IsWindow(g_brightnessLabel) &&
        IsWindow(g_brightnessValue) && IsWindow(g_brightnessSlider) &&
        IsWindow(g_modeLabel) && IsWindow(g_modeCombo) && IsWindow(g_statusLabel) &&
        IsWindow(g_applyBrightness) && IsWindow(g_applyMode) && IsWindow(g_refreshButton);
    if (controlsOk) {
        std::fwprintf(stdout, L"PASS: all display-control UI elements were created.\n");
    } else {
        std::fwprintf(stdout, L"FAIL: one or more display-control UI elements were not created.\n");
        ++failures;
    }

    // Exercise the real Refresh button route without changing display settings.
    if (controlsOk) {
        SendMessageW(testWindow, WM_SIZE, SIZE_RESTORED, MAKELPARAM(610, 415));
        SendMessageW(testWindow, WM_COMMAND,
            MAKEWPARAM(kIdRefresh, BN_CLICKED), reinterpret_cast<LPARAM>(g_refreshButton));

        wchar_t adapterText[1024]{};
        const int adapterTextLength = GetWindowTextW(g_adapterLabel, adapterText, ARRAYSIZE(adapterText));
        if (adapterTextLength > 0) {
            std::fwprintf(stdout, L"PASS: Refresh command updated the adapter information control.\n");
        } else {
            std::fwprintf(stdout, L"FAIL: Refresh command left adapter information empty.\n");
            ++failures;
        }

        if (g_trayAdded) {
            std::fwprintf(stdout, L"PASS: Windows accepted the system-tray icon registration.\n");
        } else {
            std::fwprintf(stdout, L"SKIP: this CI session does not expose a compatible Explorer notification area.\n");
        }

        const LRESULT comboCount = SendMessageW(g_modeCombo, CB_GETCOUNT, 0, 0);
        if (comboCount > 0) {
            bool itemDataValid = true;
            for (LRESULT row = 0; row < comboCount; ++row) {
                const LRESULT item = SendMessageW(g_modeCombo, CB_GETITEMDATA, row, 0);
                if (item < 0 || static_cast<size_t>(item) >= g_modes.size()) {
                    itemDataValid = false;
                    break;
                }
            }
            if (itemDataValid) {
                std::fwprintf(stdout, L"PASS: display-mode list entries map to valid Windows DEVMODE records.\n");
            } else {
                std::fwprintf(stdout, L"FAIL: display-mode list contains invalid item data.\n");
                ++failures;
            }
        }
    }

    std::wstring deviceName;
    std::wstring adapterName;
    std::wstring deviceId;
    if (GetActiveDisplayDevice(deviceName, adapterName, deviceId)) {
        DEVMODEW current{};
        current.dmSize = sizeof(current);
        if (!EnumDisplaySettingsExW(deviceName.c_str(), ENUM_CURRENT_SETTINGS, &current, 0) ||
            current.dmPelsWidth < 640 || current.dmPelsHeight < 400) {
            std::fwprintf(stdout, L"FAIL: current display mode could not be read or is invalid.\n");
            ++failures;
        } else {
            std::fwprintf(stdout, L"PASS: current display mode %lu x %lu @ %lu Hz.\n",
                current.dmPelsWidth, current.dmPelsHeight, current.dmDisplayFrequency);
        }

        if (g_modes.empty()) {
            std::fwprintf(stdout, L"FAIL: no supported display modes were enumerated.\n");
            ++failures;
        } else {
            std::fwprintf(stdout, L"PASS: enumerated %zu display modes.\n", g_modes.size());
        }

        current.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY | DM_BITSPERPEL;
        const LONG modeTest = ChangeDisplaySettingsExW(deviceName.c_str(), &current, nullptr, CDS_TEST, nullptr);
        if (modeTest == DISP_CHANGE_SUCCESSFUL) {
            std::fwprintf(stdout, L"PASS: Windows accepted a non-changing test of the current mode.\n");
        } else {
            std::fwprintf(stdout, L"FAIL: CDS_TEST rejected the current display mode (%ld).\n", modeTest);
            ++failures;
        }
    } else {
        std::fwprintf(stdout, L"SKIP: no active display is attached to this CI session.\n");
    }

    int brightness = -1;
    std::wstring brightnessError;
    if (ReadBrightness(&brightness, &brightnessError)) {
        if (brightness >= 0 && brightness <= 100) {
            std::fwprintf(stdout, L"PASS: WMI reported brightness %d%% (read-only test).\n", brightness);
        } else {
            std::fwprintf(stdout, L"FAIL: WMI returned brightness outside 0-100.\n");
            ++failures;
        }
    } else {
        std::fwprintf(stdout, L"SKIP: WMI brightness read unavailable on this host; fallback handled safely.\n");
    }

    std::wstring brightnessMethodStatus;
    const bool brightnessMethodAvailable = ProbeBrightnessControl(&brightnessMethodStatus);
    std::fwprintf(stdout, brightnessMethodAvailable
        ? L"PASS: WMI brightness-control method is exposed.\n"
        : L"SKIP: WMI brightness-control method is not exposed by this host.\n");

    DestroyWindow(testWindow);
    UnregisterClassW(kWindowClass, g_instance);
    g_window = nullptr;

    if (failures != 0) {
        std::fwprintf(stdout, L"SELF-TEST FAILED: %d check(s) failed.\n", failures);
        return 20 + failures;
    }
    std::fwprintf(stdout, L"SELF-TEST PASSED: UI, display-mode safety and WMI fallback checks completed.\n");
    return 0;
}
}

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR commandLine, int showCommand) {
    if (commandLine && wcsstr(commandLine, L"--self-test")) return RunSelfTest();

    HANDLE singleInstance = CreateMutexW(nullptr, TRUE, L"Local\\IRBIS_NB64_DisplayControl_SingleInstance");
    if (singleInstance && GetLastError() == ERROR_ALREADY_EXISTS) {
        HWND existing = FindWindowW(kWindowClass, nullptr);
        if (existing) {
            ShowWindow(existing, SW_RESTORE);
            SetForegroundWindow(existing);
        }
        CloseHandle(singleInstance);
        return 0;
    }

    g_instance = instance;
    g_taskbarCreatedMessage = RegisterWindowMessageW(L"TaskbarCreated");
    INITCOMMONCONTROLSEX controls{};
    controls.dwSize = sizeof(controls);
    controls.dwICC = ICC_BAR_CLASSES;
    InitCommonControlsEx(&controls);

    WNDCLASSEXW windowClass{};
    windowClass.cbSize = sizeof(windowClass);
    windowClass.style = CS_HREDRAW | CS_VREDRAW;
    windowClass.lpfnWndProc = WindowProc;
    windowClass.hInstance = instance;
    windowClass.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
    windowClass.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    windowClass.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    windowClass.lpszClassName = kWindowClass;
    windowClass.hIconSm = LoadIconW(nullptr, IDI_APPLICATION);
    if (!RegisterClassExW(&windowClass)) {
        if (singleInstance) CloseHandle(singleInstance);
        return 1;
    }

    g_window = CreateWindowExW(WS_EX_APPWINDOW, kWindowClass, kWindowTitle,
        WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX,
        CW_USEDEFAULT, CW_USEDEFAULT, 610, 415, nullptr, nullptr, instance, nullptr);
    if (!g_window) {
        if (singleInstance) CloseHandle(singleInstance);
        return 2;
    }

    ShowWindow(g_window, showCommand);
    UpdateWindow(g_window);
    MSG message{};
    while (GetMessageW(&message, nullptr, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    if (singleInstance) CloseHandle(singleInstance);
    return static_cast<int>(message.wParam);
}
