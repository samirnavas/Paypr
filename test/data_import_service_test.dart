import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/data/models/party_model.dart';
import 'package:paypr/data/services/data_import_service.dart';

void main() {
  test('entity CSV accepts signed balances with no permanent type column', () {
    final result = DataImportService.parseLedgerPartyCsv(
      'Name,Phone,Opening Balance\n"North, Inc.",,12.45\nSouth,,-0.50\nWest,,',
    );
    expect(result.warnings, isEmpty);
    expect(result.importedParties.map((row) => row.netBalanceInCents), [
      1245,
      -50,
      0,
    ]);
  });

  test('ledger CSV validates rows and applies opening balance direction', () {
    const header = 'Name,Type,Phone,Opening Balance';
    final valid = DataImportService.parseLedgerPartyCsv(
      '$header\n"North, Inc.",Customer,,12.45\nSupplier A,Supplier,,20.01',
    );
    expect(valid.warnings, isEmpty);
    expect(valid.importedParties.map((row) => row.name), [
      'North, Inc.',
      'Supplier A',
    ]);
    expect(valid.importedParties.map((row) => row.netBalanceInCents), [
      1245,
      -2001,
    ]);

    final invalid = DataImportService.parseLedgerPartyCsv(
      '$header\nNorth,Customer,,12.01\nnorth,Customer,,15\nSouth,Unknown,,1.234',
    );
    expect(invalid.warnings, hasLength(2));
    expect(invalid.importedParties, hasLength(1));
  });
  test(
    'ledger CSV handles BOM, CRLF, escaped quotes and multiline records',
    () {
      final result = DataImportService.parseLedgerPartyCsv(
        '\uFEFFName,Type,Phone,Opening Balance\r\n'
        ' "North ""Trading""\r\nLtd" , Customer ,,12.3\r\n'
        'North   "Trading" Ltd,Customer,,1',
      );
      expect(result.importedParties, isEmpty);
      expect(result.warnings.single, contains('Record 3'));

      final valid = DataImportService.parseLedgerPartyCsv(
        '\uFEFFName,Type,Phone,Opening Balance\r\n'
        ' "North ""Trading""\r\nLtd" , Customer ,,12.3\r\n'
        '"north ""trading"" ltd",Customer,,1',
      );
      expect(valid.importedParties.single.netBalanceInCents, 1230);
      expect(valid.warnings.single, contains('duplicate'));
    },
  );

  group('Third-Party Data Importer Tests (FR-SYN-03)', () {
    const companyId = 'cmp_import_test';

    test(
      'parseTallyXml extracts customers, suppliers, opening balances, and stock items',
      () {
        const tallyXml = '''<ENVELOPE>
  <BODY>
    <DATA>
      <TALLYMESSAGE>
        <LEDGER NAME="Apex Infotech Solutions">
          <PARENT>Sundry Debtors</PARENT>
          <PARTYGSTIN>29ABCDE1234F1ZH</PARTYGSTIN>
          <LEDGERPHONE>+91 98765 43210</LEDGERPHONE>
          <OPENINGBALANCE>150000.00</OPENINGBALANCE>
        </LEDGER>
        <LEDGER NAME="Karnataka Silicon Vendors">
          <PARENT>Sundry Creditors</PARENT>
          <PARTYGSTIN>29XYZDE9876K1Z2</PARTYGSTIN>
          <LEDGERPHONE>+91 98220 55443</LEDGERPHONE>
          <OPENINGBALANCE>45000.00</OPENINGBALANCE>
        </LEDGER>
        <STOCKITEM NAME="Industrial Control Unit MK-4">
          <BASEUNITS>PCS</BASEUNITS>
          <OPENINGBALANCE>25.0</OPENINGBALANCE>
          <OPENINGRATE>12500.00</OPENINGRATE>
          <HSNCODE>8471</HSNCODE>
        </STOCKITEM>
      </TALLYMESSAGE>
    </DATA>
  </BODY>
</ENVELOPE>''';

        final result = DataImportService.parseTallyXml(
          xmlContent: tallyXml,
          companyId: companyId,
        );

        expect(result.importedParties.length, equals(2));
        expect(result.importedItems.length, equals(1));

        final debtor = result.importedParties.firstWhere(
          (p) => p.name == 'Apex Infotech Solutions',
        );
        expect(debtor.type, equals(PartyType.customer));
        expect(debtor.gstin, equals('29ABCDE1234F1ZH'));
        expect(debtor.netBalanceInCents, equals(15000000)); // ₹1,50,000

        final creditor = result.importedParties.firstWhere(
          (p) => p.name == 'Karnataka Silicon Vendors',
        );
        expect(creditor.type, equals(PartyType.supplier));
        expect(creditor.gstin, equals('29XYZDE9876K1Z2'));

        final item = result.importedItems.first;
        expect(item.name, equals('Industrial Control Unit MK-4'));
        expect(item.currentStockQuantity, equals(25.0));
        expect(item.purchasePriceInCents, equals(1250000)); // ₹12,500
        expect(item.hsnCode, equals('8471'));
      },
    );

    test(
      'parseZohoCsv extracts contact records with proper types and GSTINs',
      () {
        const zohoCsv =
            '''Contact Name,Display Name,Contact Type,Phone,GST Identification Number (GSTIN)
"BlueStar Logistics Pvt Ltd","BlueStar Logistics","Customer","9844011223","29AAACB1122D1Z5"
"National Hardware Supplies","National Hardware","Vendor","9711099887","29BCCCD3344E1Z8"''';

        final result = DataImportService.parseZohoCsv(
          csvContent: zohoCsv,
          companyId: companyId,
        );

        expect(result.importedParties.length, equals(2));
        expect(
          result.importedParties[0].name,
          equals('BlueStar Logistics Pvt Ltd'),
        );
        expect(result.importedParties[0].type, equals(PartyType.customer));
        expect(
          result.importedParties[1].name,
          equals('National Hardware Supplies'),
        );
        expect(result.importedParties[1].type, equals(PartyType.supplier));
      },
    );

    test('parseQuickBooksIif extracts customer, vendor, and item records', () {
      const qbIif = '''!CUST	NAME	BADDR1	PHONE
CUST	Horizon Tech Innovations	MG Road Bangalore	9876501234
!VEND	NAME	BADDR1	PHONE
VEND	Southern Power Corp	Indiranagar	9823098765
!INVITEM	NAME	DESC	PRICE	COST
INVITEM	Server Rack Cabinet	42U Server Rack	45000	32000''';

      final result = DataImportService.parseQuickBooksIif(
        iifContent: qbIif,
        companyId: companyId,
      );

      expect(result.importedParties.length, equals(2));
      expect(result.importedItems.length, equals(1));
      expect(result.importedItems[0].name, equals('Server Rack Cabinet'));
      expect(result.importedItems[0].sellingPriceInCents, equals(4500000));
      expect(result.importedItems[0].purchasePriceInCents, equals(3200000));
    });

    test('parseExcelCsvAutoMapped intelligently detects and maps columns', () {
      const excelCsv = '''Customer Name,Phone,GSTIN,Opening Balance
"Prime Global Technologies","9811022334","29AAECP1234H1Z1","120000"
"Metro Retail Emporium","9822033445","29BBECP5678J1Z2","85000"''';

      final result = DataImportService.parseExcelCsvAutoMapped(
        csvContent: excelCsv,
        companyId: companyId,
      );

      expect(result.importedParties.length, equals(2));
      expect(
        result.importedParties[0].name,
        equals('Prime Global Technologies'),
      );
      expect(result.importedParties[0].netBalanceInCents, equals(12000000));
      expect(result.importedParties[1].name, equals('Metro Retail Emporium'));
    });

    test(
      'parseBusyXml extracts debtors, creditors, GSTIN, and inventory items',
      () {
        const busyXml = '''<BUSY_DATA>
  <MASTER>
    <ACCOUNT NAME="Apex Infotech Solutions">
      <GROUP>Sundry Debtors</GROUP>
      <GSTIN>29ABCDE1234F1ZH</GSTIN>
      <MOBILE>9876543210</MOBILE>
      <OP_BAL>150000.00</OP_BAL>
      <OP_BAL_TYPE>D</OP_BAL_TYPE>
    </ACCOUNT>
    <ACCOUNT NAME="Karnataka Silicon Vendors">
      <GROUP>Sundry Creditors</GROUP>
      <GSTIN>29XYZDE9876K1Z2</GSTIN>
      <MOBILE>9822055443</MOBILE>
      <OP_BAL>45000.00</OP_BAL>
      <OP_BAL_TYPE>C</OP_BAL_TYPE>
    </ACCOUNT>
    <ITEM NAME="Industrial Control Unit MK-4">
      <MAIN_UNIT>PCS</MAIN_UNIT>
      <OP_QTY>25.0</OP_QTY>
      <PUR_PRICE>10000.00</PUR_PRICE>
      <SALE_PRICE>12500.00</SALE_PRICE>
      <HSN_CODE>8471</HSN_CODE>
    </ITEM>
  </MASTER>
</BUSY_DATA>''';

        final result = DataImportService.parseBusyXml(
          xmlContent: busyXml,
          companyId: companyId,
        );

        expect(result.importedParties.length, equals(2));
        expect(result.importedItems.length, equals(1));

        final debtor = result.importedParties.firstWhere(
          (p) => p.name == 'Apex Infotech Solutions',
        );
        expect(debtor.type, equals(PartyType.customer));
        expect(debtor.gstin, equals('29ABCDE1234F1ZH'));
        expect(debtor.phoneNumber, equals('9876543210'));
        expect(debtor.netBalanceInCents, equals(15000000));

        final creditor = result.importedParties.firstWhere(
          (p) => p.name == 'Karnataka Silicon Vendors',
        );
        expect(creditor.type, equals(PartyType.supplier));
        expect(creditor.gstin, equals('29XYZDE9876K1Z2'));
        expect(creditor.netBalanceInCents, equals(4500000));

        final item = result.importedItems.first;
        expect(item.name, equals('Industrial Control Unit MK-4'));
        expect(item.unit, equals('PCS'));
        expect(item.currentStockQuantity, equals(25.0));
        expect(item.purchasePriceInCents, equals(1000000)); // ₹10,000
        expect(item.sellingPriceInCents, equals(1250000)); // ₹12,500
        expect(item.hsnCode, equals('8471'));
      },
    );
  });
}
