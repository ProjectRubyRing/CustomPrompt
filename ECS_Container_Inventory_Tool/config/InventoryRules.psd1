# ECS コンテナ構成一覧ツール - 判定ルール
# このファイルを編集すると、区分・評価（セキュリティ診断の要否）の判定を調整できます。
# 書式は PowerShell データファイル (.psd1)。文字列・数値・配列・ハッシュテーブルのみ使えます（式やスクリプトブロックは不可）。
# パターンは特記がない限りワイルドカード（* と ?、大文字小文字を区別しない）。
@{
    # ------------------------------------------------------------------ 評価（診断要否）の表示名
    Evaluation = @{
        Required  = '必要'      # 意図的に追加・変更したもの → セキュリティ診断の対象
        NotNeeded = '不要'      # ベースイメージ/ミドルウェア同梱、または最終イメージに含まれない → 対象外
        Check     = '要確認'    # 静的には判断できない / 注意が必要
        Info      = '参考'      # 構成情報（ECS では別定義が優先されるなど）
    }

    # ------------------------------------------------------------------ ベースイメージの判定
    # FROM のイメージ名（レジストリを含む全体）に Pattern が一致したら、Bundles に挙げた構成要素を「ベースイメージ同梱」として出力する。
    # VersionFromTag = $true の構成要素は、タグが「数字.数字」で始まるときだけタグを版数として表示する（それ以外は 不明）。
    # 先に書いたものほど優先する。
    BaseImages = @(
        @{ Pattern = '*jboss-eap-8/eap81-openjdk21*';  Name = 'Red Hat JBoss EAP 8.1 + OpenJDK 21 イメージ'; Vendor = 'Red Hat'
           Bundles = @(
               @{ Name = 'Red Hat JBoss EAP 8.1';              Category = 'ミドルウェア'; Version = '8.1 (イメージ名から。更新版数は不明)' }
               @{ Name = 'Red Hat build of OpenJDK 21';        Category = 'ミドルウェア'; Version = '21 (イメージ名から)' }
               @{ Name = 'Red Hat Universal Base Image 9 (OS)'; Category = 'OS';           Version = '9 (イメージ名から)' }
           ) }
        @{ Pattern = '*jboss-eap-8/*';  Name = 'Red Hat JBoss EAP 8 イメージ'; Vendor = 'Red Hat'
           Bundles = @(
               @{ Name = 'Red Hat JBoss EAP 8';                Category = 'ミドルウェア'; Version = '不明' }
               @{ Name = 'Red Hat build of OpenJDK';           Category = 'ミドルウェア'; Version = '不明' }
               @{ Name = 'Red Hat Universal Base Image 9 (OS)'; Category = 'OS';           Version = '不明' }
           ) }
        @{ Pattern = '*ubi9/openjdk-21*'; Name = 'Red Hat build of OpenJDK 21 (UBI 9) イメージ'; Vendor = 'Red Hat'
           Bundles = @(
               @{ Name = 'Red Hat build of OpenJDK 21';        Category = 'ミドルウェア'; Version = '21 (イメージ名から)' }
               @{ Name = 'Red Hat Universal Base Image 9 (OS)'; Category = 'OS';           Version = '9 (イメージ名から)' }
           ) }
        @{ Pattern = '*ubi9/ubi-minimal*'; Name = 'Red Hat UBI 9 minimal'; Vendor = 'Red Hat'
           Bundles = @( @{ Name = 'Red Hat Universal Base Image 9 minimal (OS)'; Category = 'OS'; VersionFromTag = $true } ) }
        @{ Pattern = '*ubi9/ubi-micro*'; Name = 'Red Hat UBI 9 micro'; Vendor = 'Red Hat'
           Bundles = @( @{ Name = 'Red Hat Universal Base Image 9 micro (OS)'; Category = 'OS'; VersionFromTag = $true } ) }
        @{ Pattern = '*ubi9/ubi-init*'; Name = 'Red Hat UBI 9 init'; Vendor = 'Red Hat'
           Bundles = @( @{ Name = 'Red Hat Universal Base Image 9 init (OS)'; Category = 'OS'; VersionFromTag = $true } ) }
        @{ Pattern = '*ubi9/ubi*'; Name = 'Red Hat UBI 9'; Vendor = 'Red Hat'
           Bundles = @( @{ Name = 'Red Hat Universal Base Image 9 (OS)'; Category = 'OS'; VersionFromTag = $true } ) }
        @{ Pattern = '*ubi9*'; Name = 'Red Hat UBI 9 系イメージ'; Vendor = 'Red Hat'
           Bundles = @( @{ Name = 'Red Hat Universal Base Image 9 (OS)'; Category = 'OS'; VersionFromTag = $true } ) }
    )

    # ------------------------------------------------------------------ ミドルウェア本体（明示的に入れても「ミドルウェア」として 不要 扱い）
    # dnf / microdnf / yum / rpm で入れるパッケージ名
    MiddlewarePackages = @(
        @{ Pattern = 'java-21-openjdk*';  Name = 'Red Hat build of OpenJDK 21' }
        @{ Pattern = 'java-*-openjdk*';   Name = 'Red Hat build of OpenJDK' }
        @{ Pattern = 'eap8-*';            Name = 'Red Hat JBoss EAP 8 (RPM)' }
        @{ Pattern = 'jboss-eap8*';       Name = 'Red Hat JBoss EAP 8 (RPM)' }
    )
    # COPY / ADD / curl で入れて展開するアーカイブのファイル名。Version は正規表現（1 番目のグループを版数とする）
    MiddlewareArchives = @(
        @{ Pattern = 'jboss-eap-*.zip';      Name = 'Red Hat JBoss EAP';            VersionRegex = 'jboss-eap-(\d+(?:\.\d+)*)' }
        @{ Pattern = 'jboss-eap-*.tar.gz';   Name = 'Red Hat JBoss EAP';            VersionRegex = 'jboss-eap-(\d+(?:\.\d+)*)' }
        @{ Pattern = '*openjdk-21*.tar.gz';  Name = 'Red Hat build of OpenJDK 21'; VersionRegex = 'openjdk-(21[\d.+_u-]*)' }
        @{ Pattern = '*openjdk-21*.zip';     Name = 'Red Hat build of OpenJDK 21'; VersionRegex = 'openjdk-(21[\d.+_u-]*)' }
    )
    # ミドルウェア自身の更新（パッチ適用）を示すコマンド（RUN 内の文字列に含まれるか、ワイルドカード）
    MiddlewareUpdateCommands = @(
        @{ Pattern = '*jboss-eap-installation-manager* update*'; Name = 'JBoss EAP の更新 (installation-manager)' }
        @{ Pattern = '*jboss-cli.sh*patch apply*';               Name = 'JBoss EAP のパッチ適用' }
    )
    # ミドルウェアの版数を示す ARG / ENV / LABEL の名前（正規表現）。値を版数として表示する
    VersionVariables = @(
        @{ NameRegex = '^(JBOSS_)?EAP_(VERSION|FULL_VERSION)$'; Component = 'Red Hat JBoss EAP' }
        @{ NameRegex = '^(OPENJDK|JDK|JAVA)_VERSION$';          Component = 'Red Hat build of OpenJDK' }
        @{ NameRegex = '^UBI_VERSION$';                         Component = 'Red Hat Universal Base Image' }
    )

    # ------------------------------------------------------------------ JBoss EAP に同梱されているモジュール名（module.xml の name）
    # ここに一致するモジュールを COPY で置いた場合は「同梱モジュールの上書き」として 要確認。一致しないものは「追加モジュール」として 必要。
    # 実機（素の EAP イメージ）で tools/collect-container-facts.sh を実行し、-BaselineEvidence に渡すと、その一覧も同梱扱いにする。
    EapBundledModules = @(
        'org.jboss.*', 'org.wildfly.*', 'io.undertow*', 'org.hibernate*', 'jakarta.*', 'javax.*', 'io.smallrye*',
        'org.eclipse.*', 'com.fasterxml.*', 'io.netty*', 'org.infinispan*', 'org.jgroups*', 'org.apache.activemq*',
        'org.apache.*', 'org.picketbox', 'org.bouncycastle*', 'sun.jdk', 'java.*', 'jdk.*', 'ibm.jdk', 'com.h2database.h2',
        'org.jberet*', 'org.glassfish*', 'org.reactivestreams', 'io.opentelemetry*', 'io.micrometer*', 'com.google.*',
        'org.yaml.snakeyaml', 'org.slf4j*', 'org.apache.commons*', 'com.sun.*', 'net.bytebuddy', 'org.antlr', 'org.dom4j',
        'org.codehaus.*', 'org.projectodd*', 'io.jaegertracing*', 'io.reactivex*', 'org.ow2.asm*', 'org.kohsuke*', 'gnu.getopt'
    )

    # ------------------------------------------------------------------ 既知のツール・エージェント
    # UrlPatterns: ダウンロード元 URL / ファイル名に含まれる文字列、InstallMarkers: RUN に含まれたらインストール実行とみなす文字列、
    # Binaries: 利用時のコマンド名（使用箇所の検索に使う）、Path: 既定のインストール先
    KnownTools = @(
        @{ Name = 'AWS CLI v2';                   Category = 'ツール';           UrlPatterns = @('awscli-exe-linux', 'awscliv2');                 InstallMarkers = @('aws/install');     Binaries = @('aws'); Path = '/usr/local/bin/aws' }
        @{ Name = 'jq';                           Category = 'ツール';           UrlPatterns = @('jqlang/jq', 'stedolan/jq', 'jq-linux');         InstallMarkers = @();                  Binaries = @('jq');  Path = '' }
        @{ Name = 'AWS X-Ray デーモン';            Category = 'エージェント';     UrlPatterns = @('aws-xray-daemon', 'xray-daemon');               InstallMarkers = @('xray-daemon');     Binaries = @('xray'); Path = '' }
        @{ Name = 'Amazon CloudWatch エージェント'; Category = 'エージェント';     UrlPatterns = @('amazon-cloudwatch-agent');                      InstallMarkers = @('amazon-cloudwatch-agent'); Binaries = @('amazon-cloudwatch-agent-ctl'); Path = '' }
        @{ Name = 'AWS Distro for OpenTelemetry Java エージェント'; Category = 'Javaエージェント'; UrlPatterns = @('aws-opentelemetry-agent'); InstallMarkers = @(); Binaries = @(); Path = '' }
        @{ Name = 'OpenTelemetry Java エージェント'; Category = 'Javaエージェント'; UrlPatterns = @('opentelemetry-javaagent');                      InstallMarkers = @();                  Binaries = @(); Path = '' }
        @{ Name = 'Datadog Java エージェント';     Category = 'Javaエージェント'; UrlPatterns = @('dd-java-agent');                                InstallMarkers = @();                  Binaries = @(); Path = '' }
        @{ Name = 'New Relic Java エージェント';   Category = 'Javaエージェント'; UrlPatterns = @('newrelic-java', 'newrelic.jar');                InstallMarkers = @();                  Binaries = @(); Path = '' }
        @{ Name = 'Session Manager プラグイン';    Category = 'ツール';           UrlPatterns = @('session-manager-plugin');                       InstallMarkers = @('session-manager-plugin'); Binaries = @('session-manager-plugin'); Path = '' }
        @{ Name = 'tini';                         Category = 'ツール';           UrlPatterns = @('krallin/tini');                                 InstallMarkers = @();                  Binaries = @('tini'); Path = '' }
    )

    # ------------------------------------------------------------------ JDBC ドライバ（ファイル名）。VersionRegex の 1 番目のグループを版数とする
    JdbcDrivers = @(
        @{ Pattern = 'postgresql-*.jar';      Name = 'PostgreSQL JDBC ドライバ';      VersionRegex = 'postgresql-(\d[\w.\-]*?)\.jar$' }
        @{ Pattern = 'mysql-connector-*.jar'; Name = 'MySQL Connector/J';            VersionRegex = 'mysql-connector-(?:j-|java-)?(\d[\w.\-]*?)\.jar$' }
        @{ Pattern = 'mariadb-java-client-*.jar'; Name = 'MariaDB Connector/J';      VersionRegex = 'mariadb-java-client-(\d[\w.\-]*?)\.jar$' }
        @{ Pattern = 'ojdbc*.jar';            Name = 'Oracle JDBC ドライバ';          VersionRegex = 'ojdbc\d+-(\d[\w.\-]*?)\.jar$' }
        @{ Pattern = 'mssql-jdbc-*.jar';      Name = 'Microsoft SQL Server JDBC';     VersionRegex = 'mssql-jdbc-(\d[\w.\-]*?)\.jar$' }
        @{ Pattern = 'aws-advanced-jdbc-wrapper-*.jar'; Name = 'AWS Advanced JDBC Wrapper'; VersionRegex = 'wrapper-(\d[\w.\-]*?)\.jar$' }
    )

    # パッケージ名 → そのパッケージが提供する主なコマンド（使用箇所の検索に使う。パッケージ名自体も検索する）
    PackageBinaries = @{
        'procps-ng' = @('ps', 'top', 'free', 'pgrep', 'pkill'); 'iputils' = @('ping'); 'bind-utils' = @('dig', 'nslookup', 'host')
        'net-tools' = @('netstat', 'ifconfig'); 'iproute' = @('ip', 'ss'); 'nmap-ncat' = @('nc', 'ncat'); 'vim-minimal' = @('vi')
        'vim-enhanced' = @('vim'); 'findutils' = @('find', 'xargs'); 'shadow-utils' = @('useradd', 'groupadd'); 'curl' = @('curl')
        'curl-minimal' = @('curl'); 'wget' = @('wget'); 'unzip' = @('unzip'); 'zip' = @('zip'); 'tar' = @('tar'); 'gzip' = @('gzip', 'gunzip')
        'python3' = @('python3'); 'python3-pip' = @('pip3'); 'openssl' = @('openssl'); 'hostname' = @('hostname'); 'which' = @('which')
        'less' = @('less'); 'telnet' = @('telnet'); 'tzdata' = @(); 'glibc-langpack-ja' = @(); 'git' = @('git'); 'jq' = @('jq')
        'java-21-openjdk-headless' = @('java', 'keytool'); 'java-21-openjdk-devel' = @('javac', 'jar')
    }

    # 使用されていなければデバッグ用途の可能性を注記するツール（パッケージ名・コマンド名）
    DebugTools = @('vim*', 'vi', 'less', 'telnet', 'nmap-ncat', 'nc', 'net-tools', 'bind-utils', 'iputils', 'procps-ng', 'strace', 'tcpdump', 'gdb', 'git', 'wget')

    # ------------------------------------------------------------------ ポート
    # 公開すると注意が必要なポート（番号 → 説明）。該当すると評価理由に注記する
    SensitivePorts = @{ '9990' = 'JBoss EAP 管理インターフェース (HTTP)'; '9993' = 'JBoss EAP 管理インターフェース (HTTPS)'; '8787' = 'Java リモートデバッグ (JDWP)'; '5005' = 'Java リモートデバッグ (JDWP)'; '22' = 'SSH' }

    # ------------------------------------------------------------------ 機密情報らしいもの
    SecretNamePatterns = @('*PASSWORD*', '*PASSWD*', '*SECRET*', '*TOKEN*', '*_KEY', '*API_KEY*', '*ACCESS_KEY*', '*CREDENTIAL*', '*PRIVATE*')
    SecretFilePatterns = @('*.pem', '*.key', '*.p12', '*.pfx', '*.jks', '*.keystore', '*.truststore', 'id_rsa*', 'id_ed25519*', '.env', '*.env', 'credentials', '*credentials*.json', '*.kdbx')

    # ------------------------------------------------------------------ その他
    DefaultPath = '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin'
    # JBOSS_HOME が分からないときに仮定する値（EAP 8 の Red Hat イメージは /opt/server）
    DefaultJbossHome = '/opt/server'
    # JVM オプションを渡す環境変数と、その変数を解釈する主体
    JavaOptionVariables = @{
        'JAVA_TOOL_OPTIONS' = 'JVM 自身'
        'JDK_JAVA_OPTIONS'  = 'java ランチャー (JDK 9 以降)'
        'JAVA_OPTS'         = 'standalone.sh / standalone.conf'
        'JAVA_OPTS_APPEND'  = 'Red Hat の EAP / OpenJDK イメージの起動スクリプト'
    }
    # 1 つの COPY で、特別な種類（デプロイ・モジュール・スクリプト等）以外のファイルがこの件数を超えたら 1 行にまとめる
    AggregateFileThreshold = 5
    # ビルドコンテキストを走査するときに無視するディレクトリ
    IgnoreDirectories = @('.git', '.svn', 'node_modules', '.idea', '.vscode')
}
