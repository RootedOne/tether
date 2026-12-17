import Contacts
import Foundation
import UIKit

/// Contacts.framework bridge for TetherHost (`contacts.batch`, `contact.add`, `contact.update`, `contact.star`, `contact.delete`).
public final class HostContacts {
    private let store = CNContactStore()
    private let localStore: HostStore
    private let lock = NSLock()
    private var idToIdentifier: [Int64: String] = [:]

    public init(localStore: HostStore) {
        self.localStore = localStore
    }

    public func requestAccessIfNeeded(completion: @escaping (Bool) -> Void) {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        switch status {
        case .authorized:
            completion(true)
        case .notDetermined:
            store.requestAccess(for: .contacts) { granted, _ in
                completion(granted)
            }
        default:
            completion(false)
        }
    }

    public func fetchContacts() -> (items: [HostContact], version: String)? {
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else {
            return localStore.contactsSnapshot()
        }
        let keys: [CNKeyDescriptor] = [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactThumbnailImageDataKey as CNKeyDescriptor
        ]
        let req = CNContactFetchRequest(keysToFetch: keys)
        var out: [HostContact] = []
        var mapping: [Int64: String] = [:]
        var hashAcc = Data()

        do {
            try store.enumerateContacts(with: req) { cn, _ in
                let fullName = [cn.givenName, cn.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                let name = fullName.isEmpty ? (cn.organizationName.isEmpty ? "Contact" : cn.organizationName) : fullName
                let phones: [HostPhone] = cn.phoneNumbers.map { lv in
                    let type = Self.mapLabel(lv.label)
                    let customLabel = (type == "other") ? CNLabeledValue<NSString>.localizedString(forLabel: lv.label ?? "") : nil
                    return HostPhone(n: lv.value.stringValue, type: type, label: customLabel?.isEmpty == true ? nil : customLabel)
                }
                let emails = cn.emailAddresses.map { $0.value as String }
                let photoB64 = cn.thumbnailImageData.flatMap { Self.resizedBase64JPEG($0, maxDim: 96) }
                let stableId = Self.stableInt64Id(cn.identifier)
                mapping[stableId] = cn.identifier
                hashAcc.append(Data((cn.identifier + name).utf8))
                out.append(HostContact(id: stableId, name: name, phones: phones, emails: emails, photo: photoB64, starred: false))
            }
        } catch {
            return localStore.contactsSnapshot()
        }

        lock.lock()
        idToIdentifier = mapping
        lock.unlock()

        let version = HostCrypto.sha256(hashAcc).prefix(8).hex
        return (out, version)
    }

    public func addContact(_ req: HostContactAdd) -> HostContactResult {
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else {
            let saved = localStore.saveContact(HostContact(id: 0, name: req.name, phones: req.phones, emails: req.emails ?? []))
            return HostContactResult(ok: true, id: saved.id)
        }
        let mutable = CNMutableContact()
        applyFields(req, to: mutable)
        let saveReq = CNSaveRequest()
        saveReq.add(mutable, toContainerWithIdentifier: nil)
        do {
            try store.execute(saveReq)
            let sid = Self.stableInt64Id(mutable.identifier)
            lock.lock(); idToIdentifier[sid] = mutable.identifier; lock.unlock()
            return HostContactResult(ok: true, id: sid)
        } catch {
            return HostContactResult(ok: false, err: error.localizedDescription)
        }
    }

    public func updateContact(_ req: HostContactAdd) -> HostContactResult {
        guard let targetId = req.id else { return addContact(req) }
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else {
            let saved = localStore.saveContact(HostContact(id: targetId, name: req.name, phones: req.phones, emails: req.emails ?? []))
            return HostContactResult(ok: true, id: saved.id)
        }
        lock.lock()
        let ident = idToIdentifier[targetId]
        lock.unlock()
        guard let identifier = ident else {
            let saved = localStore.saveContact(HostContact(id: targetId, name: req.name, phones: req.phones, emails: req.emails ?? []))
            return HostContactResult(ok: true, id: saved.id)
        }
        let keys: [CNKeyDescriptor] = [
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor
        ]
        do {
            let existing = try store.unifiedContact(withIdentifier: identifier, keysToFetch: keys)
            guard let mutable = existing.mutableCopy() as? CNMutableContact else {
                return HostContactResult(ok: false, err: "copy failed")
            }
            applyFields(req, to: mutable)
            let saveReq = CNSaveRequest()
            saveReq.update(mutable)
            try store.execute(saveReq)
            return HostContactResult(ok: true, id: targetId)
        } catch {
            return HostContactResult(ok: false, err: error.localizedDescription)
        }
    }

    public func starContact(id: Int64, on: Bool) -> HostContactResult {
        _ = localStore.starContact(id: id, on: on)
        return HostContactResult(ok: true, id: id)
    }

    public func deleteContact(id: Int64) -> HostContactResult {
        _ = localStore.deleteContact(id: id)
        return HostContactResult(ok: true, id: id)
    }

    private func applyFields(_ req: HostContactAdd, to mutable: CNMutableContact) {
        let parts = req.name.split(separator: " ", maxSplits: 1)
        mutable.givenName = parts.first.map(String.init) ?? req.name
        mutable.familyName = parts.count > 1 ? String(parts[1]) : ""
        mutable.phoneNumbers = req.phones.map { p in
            let label = Self.cnLabel(for: p.type, custom: p.label)
            return CNLabeledValue(label: label, value: CNPhoneNumber(stringValue: p.n))
        }
        mutable.emailAddresses = (req.emails ?? []).map {
            CNLabeledValue(label: CNLabelHome, value: $0 as NSString)
        }
    }

    private static func mapLabel(_ label: String?) -> String {
        switch label {
        case CNLabelPhoneNumberMobile, CNLabelPhoneNumberiPhone: return "mobile"
        case CNLabelHome: return "home"
        case CNLabelWork: return "work"
        case CNLabelPhoneNumberMain: return "main"
        default: return "other"
        }
    }

    private static func cnLabel(for type: String, custom: String?) -> String {
        if let custom = custom, !custom.isEmpty { return custom }
        switch type {
        case "mobile": return CNLabelPhoneNumberMobile
        case "home": return CNLabelHome
        case "work": return CNLabelWork
        case "main": return CNLabelPhoneNumberMain
        default: return CNLabelOther
        }
    }

    private static func stableInt64Id(_ ident: String) -> Int64 {
        let h = HostCrypto.sha256(Data(ident.utf8))
        let raw = h.readBE64(at: 0) & 0x7FFF_FFFF_FFFF_FFFF
        return raw == 0 ? 1 : Int64(raw)
    }

    private static func resizedBase64JPEG(_ data: Data, maxDim: CGFloat) -> String? {
        guard let img = UIImage(data: data) else { return nil }
        let maxSide = max(img.size.width, img.size.height)
        let target: UIImage
        if maxSide > maxDim, maxSide > 0 {
            let scale = maxDim / maxSide
            let sz = CGSize(width: floor(img.size.width * scale), height: floor(img.size.height * scale))
            UIGraphicsBeginImageContextWithOptions(sz, true, 1.0)
            img.draw(in: CGRect(origin: .zero, size: sz))
            target = UIGraphicsGetImageFromCurrentImageContext() ?? img
            UIGraphicsEndImageContext()
        } else {
            target = img
        }
        return target.jpegData(compressionQuality: 0.7)?.base64EncodedString()
    }
}
