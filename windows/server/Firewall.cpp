#include "Firewall.h"

#include <windows.h>
#include <netfw.h>
#include <oleauto.h>
#include <wrl/client.h>

#include <vector>

namespace ayime::firewall {
using Microsoft::WRL::ComPtr;

namespace {
// The same rule as in installer/AYIME.iss. Windows calls new networks "public" unless told
// otherwise, so the rule holds for every kind of network, but only for addresses of a local one
// (IsLanPeer in Sync.cpp checks them again).
constexpr wchar_t kRule[] = L"AY-IME LAN sync";
constexpr wchar_t kLocalAddresses[] =
    L"LocalSubnet,10.0.0.0/255.0.0.0,172.16.0.0/255.240.0.0,192.168.0.0/255.255.0.0,169.254.0.0/255.255.0.0,"
    L"100.64.0.0/255.192.0.0,fe80::/10,fc00::/7";
constexpr long kTcp = 6, kAnyProtocol = 256;

struct Text {
    BSTR value = nullptr;
    Text() = default;
    explicit Text(const wchar_t* text) : value(SysAllocString(text)) {}
    ~Text() { SysFreeString(value); }
    Text(const Text&) = delete;
    Text& operator=(const Text&) = delete;
    std::wstring str() const { return value ? std::wstring(value, SysStringLen(value)) : std::wstring(); }
};

ComPtr<INetFwPolicy2> Policy() {
    ComPtr<INetFwPolicy2> policy;
    CoCreateInstance(__uuidof(NetFwPolicy2), nullptr, CLSCTX_INPROC_SERVER, __uuidof(INetFwPolicy2),
                     reinterpret_cast<void**>(policy.GetAddressOf()));
    return policy;
}

// Every inbound rule made for `program`, by us or by the question Windows asks.
std::vector<ComPtr<INetFwRule>> RulesFor(INetFwRules* rules, const std::wstring& program) {
    std::vector<ComPtr<INetFwRule>> found;
    ComPtr<IUnknown> unknown;
    ComPtr<IEnumVARIANT> list;
    if (FAILED(rules->get__NewEnum(&unknown)) || !unknown ||
        FAILED(unknown->QueryInterface(__uuidof(IEnumVARIANT), reinterpret_cast<void**>(list.GetAddressOf()))))
        return found;
    VARIANT item;
    VariantInit(&item);
    ULONG got = 0;
    while (list->Next(1, &item, &got) == S_OK && got) {
        ComPtr<INetFwRule> rule;
        if (item.vt == VT_DISPATCH && item.pdispVal)
            item.pdispVal->QueryInterface(__uuidof(INetFwRule), reinterpret_cast<void**>(rule.GetAddressOf()));
        VariantClear(&item);
        NET_FW_RULE_DIRECTION direction = NET_FW_RULE_DIR_OUT;
        Text path;
        if (!rule || FAILED(rule->get_Direction(&direction)) || direction != NET_FW_RULE_DIR_IN ||
            FAILED(rule->get_ApplicationName(&path.value)) || !path.value)
            continue;
        wchar_t full[MAX_PATH * 2]{};
        ExpandEnvironmentStringsW(path.value, full, DWORD(std::size(full)));
        if (CompareStringOrdinal(full, -1, program.c_str(), -1, TRUE) == CSTR_EQUAL) found.push_back(rule);
    }
    return found;
}
}  // namespace

std::wstring ProgramPath() {
    wchar_t path[MAX_PATH * 2]{};
    GetModuleFileNameW(nullptr, path, DWORD(std::size(path)));
    return path;
}

const char* Name(State state) {
    return state == State::Open ? "open" : state == State::Blocked ? "blocked" : "unknown";
}

State Check(const std::wstring& program) {
    ComPtr<INetFwPolicy2> policy = Policy();
    long connected = 0;
    ComPtr<INetFwRules> rules;
    if (!policy || FAILED(policy->get_CurrentProfileTypes(&connected)) || FAILED(policy->get_Rules(&rules)) || !rules)
        return State::Unknown;
    long guarded = 0;   // connected networks with the firewall on
    for (long profile : {long(NET_FW_PROFILE2_DOMAIN), long(NET_FW_PROFILE2_PRIVATE), long(NET_FW_PROFILE2_PUBLIC)}) {
        if (!(connected & profile)) continue;
        VARIANT_BOOL on = VARIANT_FALSE, blockAll = VARIANT_FALSE;
        policy->get_FirewallEnabled(NET_FW_PROFILE_TYPE2(profile), &on);
        policy->get_BlockAllInboundTraffic(NET_FW_PROFILE_TYPE2(profile), &blockAll);
        if (!on) continue;
        if (blockAll) return State::Blocked;
        guarded |= profile;
    }
    if (!guarded) return State::Open;
    long allowed = 0;
    for (auto& rule : RulesFor(rules.Get(), program)) {
        VARIANT_BOOL enabled = VARIANT_FALSE;
        NET_FW_ACTION action = NET_FW_ACTION_BLOCK;
        long profiles = 0, protocol = 0;
        if (FAILED(rule->get_Enabled(&enabled)) || !enabled || FAILED(rule->get_Protocol(&protocol)) ||
            (protocol != kTcp && protocol != kAnyProtocol) || FAILED(rule->get_Action(&action)) ||
            FAILED(rule->get_Profiles(&profiles)))
            continue;
        if (action == NET_FW_ACTION_ALLOW) allowed |= profiles;
        else if (profiles & guarded) return State::Blocked;   // a block wins over every allow
    }
    return (guarded & ~allowed) ? State::Blocked : State::Open;
}

bool Allow(const std::wstring& program) {
    ComPtr<INetFwPolicy2> policy = Policy();
    ComPtr<INetFwRules> rules;
    if (!policy || FAILED(policy->get_Rules(&rules)) || !rules) return false;
    // Rules are removed by name, one at a time, and names need not be unique: ours are renamed first.
    const Text old(L"AY-IME LAN sync (old)");
    for (auto& rule : RulesFor(rules.Get(), program))
        if (SUCCEEDED(rule->put_Name(old.value))) rules->Remove(old.value);

    ComPtr<INetFwRule> rule;
    if (FAILED(CoCreateInstance(__uuidof(NetFwRule), nullptr, CLSCTX_INPROC_SERVER, __uuidof(INetFwRule),
                                reinterpret_cast<void**>(rule.GetAddressOf()))))
        return false;
    const Text name(kRule), path(program.c_str()), addresses(kLocalAddresses);
    rule->put_Name(name.value);
    rule->put_ApplicationName(path.value);
    rule->put_Protocol(kTcp);
    rule->put_Direction(NET_FW_RULE_DIR_IN);
    rule->put_Action(NET_FW_ACTION_ALLOW);
    rule->put_Profiles(NET_FW_PROFILE2_ALL);
    rule->put_Enabled(VARIANT_TRUE);
    if (FAILED(rule->put_RemoteAddresses(addresses.value))) return false;
    return SUCCEEDED(rules->Add(rule.Get()));
}

}  // namespace ayime::firewall
