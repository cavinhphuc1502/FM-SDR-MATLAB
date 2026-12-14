classdef FM_SDR_MATLAB < matlab.apps.AppBase
    properties (Access = public)
        UIFigure
        GainControl
        BandwidthControl
        TabGroup
        ReceiveTab
        IQTab
        IQAxes
        IQLines
        IQStatus
        IQTime
        IQPause
        IQProjections
        ScanTab
        ScanAxes
        WaterfallAxes
        PeakTable
        MetricsLabel
        ScanButton
        CancelScanButton
        ScanStatusLabel
        ScanInfoLabel
        ScanMode
        TitleLabel
        ChannelLabel
        ChannelDropDown
        FrequencyLabel
        FrequencyEdit
        FrequencySlider
        MHzLabel
        StartButton
        StopButton
        StatusLabel
        SpectrumAxes
        AudioAxes
        ChannelWaterfallAxes
        VolumeLabel
        VolumeSlider
        InfoLabel
    end

    properties (Access = private)
        iqSnapshot = []
        audioSnapshot = []
        rx = []
        timerObj = []
        isRunning = false
        ScanFs = 2.4e6
        Fs = 2.4e6
        N = 131072
        FsAudio = 48000
        Fc = 100e6
        bFM = []
        bAudio = []
        ziFM = []
        ziAudio = []
        player = []
        dcState = []
        deemph = 0
        alpha = 0
        spectrumLine = []
        audioLine = []
        frameCount = 0
        audioQueue = []
        framesPerBlock = 2
        isScanning = false
        cancelScan = false
        pendingTune = NaN
        scanFrequencies = []
        scanPowers = []
        scanPeaks = []
        waterfallHistory = []
        waterfallRows = 60
        channelWaterfallRows = 60
        channelHistory = []
        channelImage = []
        channelFreq = []
        channelColorbar = []
        isClosing = false
    end

    methods (Access = private)

        function startRadio(app)
            if app.isScanning
                return
            end
            if app.isRunning
                return
            end
            try
                app.stopRadio();

                app.Fc = app.FrequencyEdit.Value*1e6;
                if app.Fc < 87e6 || app.Fc > 108e6
                    uialert(app.UIFigure,'Tan so phai tu 87 den 108 MHz.','Tan so khong hop le');
                    return
                end

                app.Fs = 2.4e6;
                gain = app.GainControl.Value;
                gainArgs = {'EnableTunerAGC',true};
                if gain ~= -999
                    gainArgs = {'EnableTunerAGC',false,'TunerGain',gain};
                end
                app.rx = comm.SDRRTLReceiver( ...
                    'CenterFrequency',app.Fc, ...
                    'SampleRate',app.Fs, ...
                    'SamplesPerFrame',app.N, ...
                    'OutputDataType','double',gainArgs{:});

                app.bFM = fir1(160,app.BandwidthControl.Value*1e3/app.Fs);
                app.bAudio = fir1(240,16e3/(app.FsAudio/2));

                app.ziFM = zeros(length(app.bFM)-1,1);
                app.ziAudio = zeros(length(app.bAudio)-1,1);

                app.alpha = exp(-1/(app.FsAudio*75e-6));
                app.deemph = 0;
                app.dcState = zeros(1,1);
                app.frameCount = 0;
                app.resetChannelWaterfall();
                app.clearIQ();
                app.audioQueue = [];

                app.player = audioDeviceWriter('SampleRate',app.FsAudio);

                app.isRunning = true;
                app.StartButton.Enable = 'off';
                app.setReceiverSettingsEnabled('off');
                app.StopButton.Enable = 'on';
                app.StatusLabel.Text = sprintf('Dang thu %.2f MHz...',app.Fc/1e6);

                app.timerObj = timer( ...
                    'ExecutionMode','fixedRate', ...
                    'Period',0.03, ...
                    'BusyMode','drop', ...
                    'TimerFcn',@(~,~)app.processFrame());
                start(app.timerObj);

            catch ME
                app.isRunning = false;
                if ~isempty(app.rx)
                    try, release(app.rx); catch, end
                    app.rx = [];
                end
                if ~isempty(app.player)
                    try, release(app.player); catch, end
                    app.player = [];
                end
                app.stopRadio();
                uialert(app.UIFigure,ME.message,'Loi khoi dong RTL-SDR');
            end
        end

        function stopRadio(app)
            app.isRunning = false;
            if ~isempty(app.IQStatus) && isvalid(app.IQStatus)
                app.IQStatus.Text = 'Stopped - last IQ snapshot';
            end

            if ~isempty(app.timerObj)
                try, stop(app.timerObj); catch, end
                try, delete(app.timerObj); catch, end
                app.timerObj = [];
            end

            if ~isempty(app.rx)
                try, release(app.rx); catch, end
                app.rx = [];
            end

            if ~isempty(app.player)
                try, release(app.player); catch, end
                app.player = [];
            end

            app.audioQueue = [];
            app.setReceiverSettingsEnabled('on');
            if ~isempty(app.StartButton) && isvalid(app.StartButton)
                app.StartButton.Enable = 'on';
            end
            if ~isempty(app.StopButton) && isvalid(app.StopButton)
                app.StopButton.Enable = 'off';
            end
            if ~isempty(app.StatusLabel) && isvalid(app.StatusLabel)
                app.StatusLabel.Text = 'Da dung';
            end
        end

        function setReceiverSettingsEnabled(app,state)
            controls = {app.GainControl,app.BandwidthControl};
            for k = 1:numel(controls)
                if ~isempty(controls{k}) && isvalid(controls{k})
                    controls{k}.Enable = state;
                end
            end
        end

        function processFrame(app)
            if ~app.isRunning || isempty(app.rx)
                return
            end

            try
                audioBlock = [];
                iqPlot = [];

                for n = 1:app.framesPerBlock
                    iq = app.rx();
                    if isempty(iq)
                        return
                    end

                    iq = iq - mean(iq);

                    [iq,app.ziFM] = filter(app.bFM,1,iq,app.ziFM);

                    fm = angle(iq(2:end).*conj(iq(1:end-1)));

                    audio = fm*(app.Fs/2.4e6); % Keep demodulation gain consistent across Fs.

                    audioBlock = [audioBlock; audio]; %#ok<AGROW>
                    iqPlot = iq;
                end

                audioBlock = resample(audioBlock,app.FsAudio,app.Fs);
                [audioBlock,app.ziAudio] = filter(app.bAudio,1,audioBlock,app.ziAudio);

                % De-emphasis 75 us
                for k = 1:length(audioBlock)
                    app.deemph = app.alpha*app.deemph + (1-app.alpha)*audioBlock(k);
                    audioBlock(k) = app.deemph;
                end

                % DC blocker
                [audioBlock,app.dcState] = filter([1 -1],[1 -0.995],audioBlock,app.dcState);

                % Fixed gain, no frame-by-frame AGC
                audioBlock = audioBlock*3*app.VolumeSlider.Value;
                audioBlock = max(min(audioBlock,0.95),-0.95);

                % Giữ một block dự phòng để hạn chế underflow
                app.audioQueue = [app.audioQueue; audioBlock]; %#ok<AGROW>

                targetSamples = round(0.08*app.FsAudio);
                if length(app.audioQueue) >= targetSamples
                    sendSamples = min(length(app.audioQueue),round(0.18*app.FsAudio));
                    out = app.audioQueue(1:sendSamples);
                    app.audioQueue(1:sendSamples) = [];

                    if ~isempty(app.player)
                        app.player(out);
                    end
                end

                app.frameCount = app.frameCount + 1;

                if mod(app.frameCount,2) == 0 && ~isempty(iqPlot)
                    M = min(length(iqPlot),32768);
                    x = iqPlot(1:M);
                    w = hann(M);
                    X = fftshift(fft(x.*w));
                    P = abs(X).^2/(app.Fs*sum(w.^2));
                    f = (-M/2:M/2-1)*app.Fs/M/1e3;
                    app.updateChannelWaterfall(f,10*log10(P+eps));

                    mask = abs(f) <= 300;
                    pDb = 10*log10(P+eps);
                    if isempty(app.spectrumLine) || ~isgraphics(app.spectrumLine)
                        app.spectrumLine = plot(app.SpectrumAxes,f(mask),pDb(mask),'LineWidth',1,'Color',[0.13 0.83 0.93]);
                        grid(app.SpectrumAxes,'on');
                        xlim(app.SpectrumAxes,[-300 300]);
                        ylim(app.SpectrumAxes,[-155 -25]);
                        xlabel(app.SpectrumAxes,'Offset (kHz)');
                        ylabel(app.SpectrumAxes,'Digital PSD (dB/Hz)');
                    else
                        set(app.spectrumLine,'XData',f(mask),'YData',pDb(mask));
                    end
                    title(app.SpectrumAxes,sprintf('RF Spectrum (filtered) - %.2f MHz',app.Fc/1e6));

                    t = (0:length(audioBlock)-1)/app.FsAudio;
                    if isempty(app.audioLine) || ~isgraphics(app.audioLine)
                        app.audioLine = plot(app.AudioAxes,t,audioBlock,'LineWidth',1,'Color',[0.29 0.87 0.50]);
                        grid(app.AudioAxes,'on');
                        ylim(app.AudioAxes,[-1 1]);
                        title(app.AudioAxes,'Audio Waveform');
                        xlabel(app.AudioAxes,'Time (s)');
                        ylabel(app.AudioAxes,'Amplitude');
                    else
                        set(app.audioLine,'XData',t,'YData',audioBlock);
                    end
                    xlim(app.AudioAxes,[0 max(t)]);
                    if app.TabGroup.SelectedTab == app.IQTab
                        if ~app.IQPause.Value
                            app.iqSnapshot = iqPlot;
                            app.audioSnapshot = audioBlock;
                            app.updateIQ();
                        end
                    end
                    drawnow limitrate
                end

            catch ME
                app.stopRadio();
                if isvalid(app.UIFigure)
                    uialert(app.UIFigure,ME.message,'Loi khi thu FM');
                end
            end
        end

        function tuneFrequency(app, freqMHz)
            % Manual tuning in steps of 0.1 MHz.
            freqMHz = max(87, min(108, round(freqMHz*10)/10));
            newFc = freqMHz*1e6;
            if app.isScanning
                app.pendingTune = freqMHz;
                app.cancelScan = true;
                return
            end
            if app.isRunning && ~isempty(app.rx)
                try
                    % Retune the existing receiver without closing the UI.
                    app.rx.CenterFrequency = newFc;
                catch ME
                    uialert(app.UIFigure,ME.message,'Loi doi tan so');
                    return
                end
                app.audioQueue = [];
                app.ziFM = zeros(length(app.bFM)-1,1);
                app.ziAudio = zeros(length(app.bAudio)-1,1);
                app.deemph = 0;
                app.dcState = zeros(1,1);
            end
            changed = app.Fc ~= newFc;
            app.Fc = newFc;
            if changed
                app.resetChannelWaterfall();
                app.clearIQ();
            end
            app.FrequencyEdit.Value = freqMHz;
            app.FrequencySlider.Value = freqMHz;
            app.StatusLabel.Text = sprintf('Tan so: %.1f MHz',freqMHz);
        end

        function resetChannelWaterfall(app)
            app.channelHistory = nan(app.channelWaterfallRows,601);
            app.channelFreq = -300:300;
            ax = app.ChannelWaterfallAxes;
            if isempty(app.channelImage) || ~isgraphics(app.channelImage)
                app.channelImage = imagesc(ax,app.channelFreq, ...
                    1:app.channelWaterfallRows,app.channelHistory);
                colormap(ax,turbo(256));
                app.channelColorbar = colorbar(ax);
                app.channelColorbar.Label.String = 'Digital PSD (dB/Hz)';
            else
                app.channelImage.CData = app.channelHistory;
            end
            app.channelImage.AlphaData = double(isfinite(app.channelHistory));
            ax.YDir = 'reverse';
            ax.XLim = [-300 300];
            ax.YLim = [0.5 app.channelWaterfallRows+0.5];
            clim(ax,[-130 -45]);
            title(ax,sprintf('Waterfall FM - %.2f MHz',app.Fc/1e6));
            xlabel(ax,'Offset (kHz)');
            ylabel(ax,'Frame (newest first)');
        end

        function updateChannelWaterfall(app,f,pDb)
            % Reuse the existing FFT; no extra SDR reads or FFT calls.
            row = interp1(f,pDb(:).',app.channelFreq,'linear',nan);
            app.channelHistory = [row; app.channelHistory(1:end-1,:)];
            app.channelImage.CData = app.channelHistory;
            app.channelImage.AlphaData = double(isfinite(app.channelHistory));
        end

        function cb = makeTuneCallback(app, stepMHz)
            % Luu rieng buoc do cho tung nut, tranh dung chung bien vong lap.
            cb = @(~,~)app.tuneFrequency(app.FrequencyEdit.Value + stepMHz);
        end

        function channelChanged(app)
            switch app.ChannelDropDown.Value
                case 'VOV2 - 96.5 MHz'
                    app.tuneFrequency(96.5);
                case 'VOV1 - 100.0 MHz'
                    app.tuneFrequency(100.0);
                case 'VOV3 - 102.7 MHz'
                    app.tuneFrequency(102.7);
                case 'VOV5 - 90.0 MHz'
                    app.tuneFrequency(90.0);
            end
        end

        function startButtonPushed(app)
            app.startRadio();
        end

        function stopButtonPushed(app)
            app.stopRadio();
        end

        function closeApp(app)
            app.isClosing = true;
            app.cancelScan = true;
            app.pendingTune = NaN;
            app.stopRadio();
            if ~app.isScanning && ~isempty(app.UIFigure) && isvalid(app.UIFigure)
                delete(app.UIFigure);
            else
                app.UIFigure.Visible = 'off';
            end
        end

        function scanBand(app)
            % Sequential continuous sweep: one RTL-SDR, no simultaneous FM audio.
            if app.isScanning || app.isClosing, return; end
            app.stopRadio();
            app.isScanning = true;
            app.cancelScan = false;
            app.pendingTune = NaN;
            app.ScanButton.Enable = 'off';
            app.CancelScanButton.Enable = 'on';
            app.StartButton.Enable = 'off';
            scanRx = [];
            gridMHz = 87:0.01:108;
            centers = 87.5:1:107.5;
            sweepCount = 0;
            scanSamples = app.N;
            if strcmp(app.ScanMode.Value,'Balanced (65536)')
                scanSamples = 65536;
            end
            app.ScanMode.Enable = 'off';
            scanWindow = hann(8192,'periodic');
            lastError = [];
            try
                scanRx = comm.SDRRTLReceiver( ...
                    'CenterFrequency',centers(1)*1e6, ...
                    'SampleRate',app.ScanFs, ...
                    'SamplesPerFrame',scanSamples, ...
                    'OutputDataType','double');
                app.scanFrequencies = gridMHz;
                app.scanPowers = nan(size(gridMHz));
                app.scanPeaks = [];
                app.waterfallHistory = nan(app.waterfallRows,numel(gridMHz));
                cla(app.ScanAxes);
                hSpectrum = plot(app.ScanAxes,gridMHz,nan(size(gridMHz)), ...
                    'Color',[0.12 0.67 0.98],'LineWidth',1.15);
                hold(app.ScanAxes,'on');
                hPeaks = plot(app.ScanAxes,nan,nan,'v','LineStyle','none', ...
                    'Color',[1 .73 .2],'MarkerFaceColor',[1 .73 .2], ...
                    'MarkerSize',6);
                hold(app.ScanAxes,'off');
                hSpectrum.ButtonDownFcn = @(~,evt)app.spectrumClicked(evt);
                hPeaks.ButtonDownFcn = @(~,evt)app.spectrumClicked(evt);
                app.ScanAxes.ButtonDownFcn = @(~,evt)app.spectrumClicked(evt);
                app.ScanAxes.XLim = [87 108];
                app.ScanAxes.YLim = [-160 -30];
                grid(app.ScanAxes,'on');

                cla(app.WaterfallAxes);
                hWater = imagesc(app.WaterfallAxes,gridMHz,1:app.waterfallRows, ...
                    app.waterfallHistory);
                app.WaterfallAxes.YDir = 'reverse';
                app.WaterfallAxes.XLim = [87 108];
                app.WaterfallAxes.YLim = [0.5 app.waterfallRows+0.5];
                colormap(app.WaterfallAxes,turbo(256));
                clim(app.WaterfallAxes,[-115 -50]);
                hWater.HitTest = 'off';
                app.WaterfallAxes.ButtonDownFcn = @(~,evt)app.waterfallClicked(evt);

                while ~app.cancelScan && ~app.isClosing && isvalid(app.UIFigure)
                    sweepCount = sweepCount + 1;
                    powerDb = nan(size(gridMHz));
                    for k = 1:numel(centers)
                        if app.cancelScan || app.isClosing || ~isvalid(app.UIFigure)
                            break
                        end
                        fcMHz = centers(k);
                        scanRx.CenterFrequency = fcMHz*1e6;
                        scanRx(); % Discard transient samples after tuning.
                        iq = scanRx();
                        if ~isempty(iq)
                            iq = double(iq(:));
                            iq = iq - mean(iq);
                            [psd,fHz] = pwelch(iq,scanWindow, ...
                                4096,8192,app.ScanFs,'centered');
                            pDb = 10*log10(max(psd,realmin));
                            valid = abs(fHz) >= 30e3 & abs(fHz) <= 550e3;
                            fMHz = fcMHz + fHz(valid)/1e6;
                            localP = interp1(fMHz,pDb(valid),gridMHz,'linear',nan);
                            idx = isfinite(localP);
                            first = idx & ~isfinite(powerDb);
                            powerDb(first) = localP(first);
                            overlap = idx & ~first;
                            powerDb(overlap) = max(powerDb(overlap),localP(overlap));
                        end
                        displayPower = app.scanPowers;
                        validDisplay = isfinite(powerDb);
                        displayPower(validDisplay) = powerDb(validDisplay);
                        hSpectrum.YData = displayPower;
                        app.ScanStatusLabel.Text = sprintf( ...
                            'Scanning | Sweep %d | %.1f MHz (%d/%d)', ...
                            sweepCount,fcMHz,k,numel(centers));
                        drawnow limitrate; % Keep cancel/close/tune buttons responsive.
                    end
                    if app.cancelScan || app.isClosing, break; end
                    app.scanPowers = powerDb;
                    hSpectrum.YData = powerDb;
                    % Detect candidates from locally prominent spectral peaks.
                    [peakF,peakP,peakProm] = app.detectStations(gridMHz,powerDb);
                    app.scanPeaks = peakF;
                    hPeaks.XData = peakF;
                    hPeaks.YData = peakP;
                    app.waterfallHistory = [powerDb; app.waterfallHistory(1:end-1,:)];
                    hWater.CData = app.waterfallHistory;
                    app.MetricsLabel.Text = sprintf( ...
                        'Sweeps: %d | Peaks: %d | Max PSD: %.1f dB/Hz | Max prominence: %.1f dB', ...
                        sweepCount,numel(peakF),app.safeMax(powerDb(isfinite(powerDb))), ...
                        app.safeMax(peakProm));
                    if isempty(peakF)
                        app.PeakTable.Data = cell(0,3);
                    else
                        app.PeakTable.Data = [num2cell(round(peakF(:),2)), ...
                            num2cell(round(peakP(:),1)), ...
                            num2cell(round(peakProm(:),1))];
                    end
                    drawnow limitrate;
                end
            catch ME
                lastError = ME;
            end
            if ~isempty(scanRx)
                try, release(scanRx); catch, end
            end
            app.isScanning = false;
            if app.isClosing
                if ~isempty(app.UIFigure) && isvalid(app.UIFigure)
                    delete(app.UIFigure);
                end
                return
            end
            if ~isempty(app.UIFigure) && isvalid(app.UIFigure)
                app.ScanButton.Enable = 'on';
                app.ScanMode.Enable = 'on';
                app.CancelScanButton.Enable = 'off';
                app.StartButton.Enable = 'on';
                if isempty(lastError)
                    app.ScanStatusLabel.Text = sprintf('Da dung sau %d luot quet',sweepCount);
                else
                    app.ScanStatusLabel.Text = 'Loi quet pho';
                    uialert(app.UIFigure,lastError.message,'Loi quet RTL-SDR');
                end
                if isfinite(app.pendingTune) && isempty(lastError)
                    target = app.pendingTune;
                    app.pendingTune = NaN;
                    app.TabGroup.SelectedTab = app.ReceiveTab;
                    app.tuneFrequency(target);
                    app.startRadio();
                end
            end
        end

        function v = safeMax(~,x)
            if isempty(x), v = 0; else, v = max(x); end
        end

        function [freq,power,prom] = detectStations(~,f,p)
            % Peak prominence is a candidate detector, NOT decoded FM quality.
            good = isfinite(p);
            freq = []; power = []; prom = [];
            if nnz(good) < 100, return; end
            filled = interp1(f(good),p(good),f,'linear','extrap');
            smoothed = movmean(filled,9);
            [pk,loc,~,pr] = findpeaks(smoothed,f, ...
                'MinPeakDistance',0.16,'MinPeakProminence',8);
            baseline = median(smoothed);
            keep = pk > baseline + 10 & loc >= 87 & loc <= 108;
            freq = loc(keep); power = pk(keep); prom = pr(keep);
            [freq,ord] = sort(freq);
            power = power(ord); prom = prom(ord);
        end

        function spectrumClicked(app,evt)
            if isempty(app.scanPeaks), return; end
            if isprop(evt,'IntersectionPoint')
                f = evt.IntersectionPoint(1);
            else
                f = app.ScanAxes.CurrentPoint(1,1);
            end
            app.choosePeak(f);
        end

        function waterfallClicked(app,evt)
            if isempty(app.scanPeaks), return; end
            if isprop(evt,'IntersectionPoint')
                f = evt.IntersectionPoint(1);
            else
                f = app.WaterfallAxes.CurrentPoint(1,1);
            end
            app.choosePeak(f);
        end

        function peakTableSelected(app,evt)
            if isempty(evt.Indices), return; end
            row = evt.Indices(1,1);
            data = app.PeakTable.Data;
            if row <= size(data,1)
                app.selectStation(data{row,1});
            end
        end

        function choosePeak(app,f)
            [dist,idx] = min(abs(app.scanPeaks-f));
            if isempty(idx) || dist > 0.3, return; end
            app.selectStation(app.scanPeaks(idx));
        end

        function selectStation(app,f)
            % Tune to a 0.1 MHz grid; do not start receiver before scan releases.
            f = max(87,min(108,round(f*10)/10));
            if app.isScanning
                app.pendingTune = f;
                app.cancelScan = true;
                app.ScanStatusLabel.Text = sprintf('Dang dung quet de nghe %.1f MHz...',f);
            else
                app.TabGroup.SelectedTab = app.ReceiveTab;
                app.tuneFrequency(f);
                app.startRadio();
            end
        end

        function cancelBandScan(app)
            app.pendingTune = NaN;
            app.cancelScan = true;
        end

        function buildIQ(app)
            g = uigridlayout(app.IQTab,[3 2]);
            g.RowHeight = {40,'2x','1x'};
            g.ColumnWidth = {'1x','1x'};
            g.Padding = [14 10 14 10];
            g.BackgroundColor = [0.10 0.15 0.23];
            bar = uigridlayout(g,[1 5]);
            bar.Layout.Row = 1; bar.Layout.Column = [1 2];
            bar.ColumnWidth = {'1x',90,100,100,110};
            bar.Padding = [0 0 0 0]; bar.BackgroundColor = g.BackgroundColor;
            app.IQStatus = uilabel(bar,'Text','Start FM Receiver first', ...
                'FontColor',[.88 .93 .98],'FontSize',13);
            uilabel(bar,'Text','Time span','FontColor',[.88 .93 .98]);
            app.IQTime = uidropdown(bar,'Items',{'0.1 ms','0.25 ms','0.5 ms','1 ms','5 ms','10 ms'}, ...
                'ItemsData',[0.1 .25 .5 1 5 10],'Value',0.1,'ValueChangedFcn',@(~,~)app.updateIQ());
            app.IQPause = uibutton(bar,'state','Text','Pause view', ...
                'ValueChangedFcn',@(~,~)app.updateIQ());
            uibutton(bar,'push','Text','Reset View','ButtonPushedFcn',@(~,~)app.resetIQView());
            app.IQAxes = gobjects(1,3); app.IQLines = gobjects(1,3);
            app.IQProjections = gobjects(1,3);
            ax = uiaxes(g); ax.Layout.Row = 2; ax.Layout.Column = [1 2];
            app.IQAxes(1) = ax;
            app.IQLines(1) = plot3(ax,nan,nan,nan,'Color',[1 .73 .2],'LineWidth',1.5);
            hold(ax,'on');
            colors = [.13 .83 .93; .72 .48 .98; .95 .95 .95];
            for k = 1:3
                app.IQProjections(k) = plot3(ax,nan,nan,nan,'Color',colors(k,:),'LineWidth',1);
            end
            hold(ax,'off');
            xlabel(ax,'Time (ms)'); ylabel(ax,'I'); zlabel(ax,'Q');
            title(ax,'3D IQ trajectory and orthogonal projections');
            legend(ax,[app.IQLines(1) app.IQProjections],{'IQ trajectory','I(t) projection','Q(t) projection','I-Q projection'},'Location','northeast');
            view(ax,[-38 24]); grid(ax,'on'); box(ax,'on');
            ax.ZColor = [.88 .93 .98]; ax.ZLabel.Color = ax.ZColor;
            ax.Interactions = [rotateInteraction zoomInteraction];
            for k = 2:3
                ax = uiaxes(g); ax.Layout.Row = 3; ax.Layout.Column = k-1;
                app.IQAxes(k) = ax;
                if k == 2
                    c = [1 .73 .2]; name = 'Instantaneous Frequency Offset'; unit = 'Offset (kHz)';
                else
                    c = [.29 .87 .50]; name = 'Demodulated Audio'; unit = 'Amplitude';
                end
                app.IQLines(k) = plot(ax,nan,nan,'Color',c,'LineWidth',1);
                title(ax,name); xlabel(ax,'Time (ms)'); ylabel(ax,unit); grid(ax,'on');
            end
            for k = 1:3
                ax = app.IQAxes(k);
                ax.Color = [.063 .094 .153]; ax.XColor = [.88 .93 .98]; ax.YColor = ax.XColor;
                ax.Title.Color = ax.XColor; ax.XLabel.Color = ax.XColor; ax.YLabel.Color = ax.XColor;
            end
        end

        function resetIQView(app)
            view(app.IQAxes(1),[-38 24]);
            app.updateIQ();
        end

        function clearIQ(app)
            app.iqSnapshot = []; app.audioSnapshot = [];
            for k = 1:numel(app.IQLines)
                if isgraphics(app.IQLines(k))
                    set(app.IQLines(k),'XData',nan,'YData',nan);
                    if k == 1, set(app.IQLines(k),'ZData',nan); end
                end
            end
            for k = 1:numel(app.IQProjections)
                if isgraphics(app.IQProjections(k)), set(app.IQProjections(k),'XData',nan,'YData',nan,'ZData',nan); end
            end
            if ~isempty(app.IQPause), app.IQPause.Value = false; end
            if ~isempty(app.IQStatus), app.IQStatus.Text = 'Waiting for IQ samples...'; end
        end

        function updateIQ(app)
            span = app.IQTime.Value;
            n = min(numel(app.iqSnapshot),round(span*app.Fs/1000));
            if n < 2, return; end
            z = app.iqSnapshot(end-n+1:end); z = z(:);
            t = (0:n-1)'/app.Fs*1e3;
            df = angle(z(2:end).*conj(z(1:end-1)))*app.Fs/(2*pi*1e3);
            % Display the same samples on three orthogonal box faces.
            amp = max(.05,1.15*max(abs(z)));
            idx = unique(round(linspace(1,n,min(n,6000))));
            tt = t(idx); ii = real(z(idx)); qq = imag(z(idx));
            set(app.IQLines(1),'XData',tt,'YData',ii,'ZData',qq);
            set(app.IQProjections(1),'XData',tt,'YData',ii,'ZData',-amp*ones(size(tt)));
            set(app.IQProjections(2),'XData',tt,'YData',-amp*ones(size(tt)),'ZData',qq);
            set(app.IQProjections(3),'XData',zeros(size(tt)),'YData',ii,'ZData',qq);
            ax = app.IQAxes(1);
            xlim(ax,[0 span]); ylim(ax,[-amp amp]); zlim(ax,[-amp amp]);
            pbaspect(ax,[2.5 1 1]);
            set(app.IQLines(2),'XData',t(2:end),'YData',df);
            na = min(numel(app.audioSnapshot),round(span*app.FsAudio/1000));
            if na > 0
                y = app.audioSnapshot(end-na+1:end);
                set(app.IQLines(3),'XData',(0:na-1)/app.FsAudio*1000,'YData',y);
            end
            for k = 2:3, xlim(app.IQAxes(k),[0 span]); end
            ylim(app.IQAxes(2),[-1 1]*max(100,1.05*max(abs(df))));
            ylim(app.IQAxes(3),[-1 1]);
            if ~app.isRunning, state = 'Stopped'; elseif app.IQPause.Value, state = 'Paused'; else, state = 'Live'; end
            app.IQStatus.Text = sprintf('%s | %.2f MHz | IQ after FIR',state,app.Fc/1e6);
        end

        function createComponents(app)
            app.UIFigure = uifigure('Visible','off');
            app.UIFigure.Position = [80 55 1450 880];
            app.UIFigure.Name = 'FM Radio | RTL-SDR';
            app.UIFigure.Color = [0.063 0.094 0.153];
            app.UIFigure.CloseRequestFcn = @(~,~)app.closeApp();


            root = uigridlayout(app.UIFigure,[2 1]);
            root.RowHeight = {52,'1x'};
            root.BackgroundColor = [0.063 0.094 0.153];
            root.ColumnWidth = {'1x'};
            root.Padding = [6 6 6 6];
            banner = uigridlayout(root,[1 3]);
            banner.Layout.Row = 1; banner.Layout.Column = 1;
            banner.ColumnWidth = {200,'1x',200};
            banner.BackgroundColor = [0.118 0.243 0.533];
            banner.Padding = [8 2 8 2];
            logoPath = fullfile(fileparts(mfilename('fullpath')),'IUH_logo.png');
            if exist(logoPath,'file')
                logo = uiimage(banner,'ImageSource',logoPath,'ScaleMethod','fit');
            else
                logo = uilabel(banner,'Text','IUH','FontColor',[1 1 1]);
            end
            logo.Layout.Column = 1;
            heading = uilabel(banner,'Text','FM SPECTRUM & RECEIVER','FontSize',25,'FontWeight','bold', ...
                'FontColor',[1 1 1],'HorizontalAlignment','center');
            heading.Layout.Column = 2;
            tag = uilabel(banner,'Text','RTL-SDR | 87 - 108 MHz', ...
                'FontColor',[1 1 1],'HorizontalAlignment','right');
            tag.Layout.Column = 3;
            app.TabGroup = uitabgroup(root);
            app.TabGroup.Layout.Row = 2;
            app.TabGroup.Layout.Column = 1;
            app.ScanTab = uitab(app.TabGroup,'Title','1 - FM Scanner');
            app.ReceiveTab = uitab(app.TabGroup,'Title','2 - FM Receiver');
            app.IQTab = uitab(app.TabGroup,'Title','3 - FM IQ 3D');
            app.buildIQ();
            app.TabGroup.SelectedTab = app.ScanTab;

            sg = uigridlayout(app.ScanTab,[5 2]);
            sg.RowHeight = {34,38,26,'1x','1x'};
            sg.ColumnWidth = {'2x','1x'};
            sg.Padding = [14 10 14 10];
            sg.RowSpacing = 10;
            bar = uigridlayout(sg,[1 4]);
            bar.Layout.Row = 2; bar.Layout.Column = [1 2];
            bar.ColumnWidth = {130,130,190,'1x'}; bar.Padding = [0 0 0 0];
            app.ScanInfoLabel = uilabel(sg,'Text', ...
                'FM Scanner | 87 - 108 MHz', ...
                'FontSize',22,'FontWeight','bold', ...
                'HorizontalAlignment','center');
            app.ScanInfoLabel.Layout.Row = 1; app.ScanInfoLabel.Layout.Column = [1 2];
            app.ScanButton = uibutton(bar,'push','Text','START SCAN', ...
                'ButtonPushedFcn',@(~,~)app.scanBand());
            app.CancelScanButton = uibutton(bar,'push','Text','STOP SCAN', ...
                'Enable','off','ButtonPushedFcn',@(~,~)app.cancelBandScan());
            app.ScanMode = uidropdown(bar,'Items',{'Quality (131072)','Balanced (65536)'}, ...
                'Value','Quality (131072)');
            app.ScanStatusLabel = uilabel(bar,'Text','Ready', ...
                'HorizontalAlignment','center');
            app.MetricsLabel = uilabel(sg,'Text', ...
                'Sweeps: 0 | Peaks: 0', ...
                'HorizontalAlignment','center','FontWeight','bold');
            app.MetricsLabel.Layout.Row = 3; app.MetricsLabel.Layout.Column = [1 2];
            app.ScanAxes = uiaxes(sg);
            app.ScanAxes.Layout.Row = 4; app.ScanAxes.Layout.Column = [1 2];
            title(app.ScanAxes,'RF Spectrum');
            xlabel(app.ScanAxes,'Frequency (MHz)');
            ylabel(app.ScanAxes,'Relative PSD (dB/Hz)');
            xlim(app.ScanAxes,[87 108]);
            ylim(app.ScanAxes,[-160 -30]);
            grid(app.ScanAxes,'on');
            app.WaterfallAxes = uiaxes(sg);
            app.WaterfallAxes.Layout.Row = 5; app.WaterfallAxes.Layout.Column = 1;
            title(app.WaterfallAxes,'FM Band Waterfall');
            xlabel(app.WaterfallAxes,'Frequency (MHz)');
            ylabel(app.WaterfallAxes,'Sweep (newest first)');
            tablePanel = uipanel(sg,'Title','Detected FM Channels','FontWeight','bold');
            tablePanel.Layout.Row = 5; tablePanel.Layout.Column = 2;
            tg = uigridlayout(tablePanel,[1 1]); tg.Padding = [5 5 5 5];
            app.PeakTable = uitable(tg, ...
                'ColumnName',{'MHz','dB/Hz','Prom. (dB)'}, ...
                'ColumnEditable',[false false false], ...
                'CellSelectionCallback',@(~,evt)app.peakTableSelected(evt));
            app.PeakTable.Data = cell(0,3);
            app.PeakTable.Layout.Row = 1; app.PeakTable.Layout.Column = 1;

            app.PeakTable.ColumnWidth = {'auto','auto','auto'};
            rg = uigridlayout(app.ReceiveTab,[7 2]);
            rg.RowHeight = {28,38,48,42,'6x','5x',42};
            rg.RowSpacing = 8;
            rg.ColumnWidth = {'1x','1x'}; rg.Padding = [14 10 14 10];
            controls = uigridlayout(rg,[1 8]);
            controls.Layout.Row = 2; controls.Layout.Column = [1 2];
            controls.ColumnWidth = {55,'1x',65,100,40,85,85,'1x'};
            controls.Padding = [0 0 0 0];
            tune = uigridlayout(rg,[1 5]);
            tune.Layout.Row = 3; tune.Layout.Column = [1 2];
            tune.ColumnWidth = {'1x',85,85,85,85}; tune.Padding = [12 0 0 0];
            footer = uigridlayout(rg,[1 3]);
            footer.Layout.Row = 7; footer.Layout.Column = [1 2];
            footer.ColumnWidth = {65,250,'1x'}; footer.Padding = [0 0 0 0];
            app.TitleLabel = uilabel(rg,'Text','FM Receiver', ...
                'FontSize',18,'FontWeight','bold','HorizontalAlignment','center');
            app.TitleLabel.Layout.Row = 1; app.TitleLabel.Layout.Column = [1 2];
            app.ChannelLabel = uilabel(controls,'Text','Preset:');
            app.ChannelDropDown = uidropdown(controls, ...
                'Items',{'VOV2 - 96.5 MHz','VOV1 - 100.0 MHz', ...
                'VOV3 - 102.7 MHz','VOV5 - 90.0 MHz','Nhap tan so'}, ...
                'Value','VOV1 - 100.0 MHz', ...
                'ValueChangedFcn',@(~,~)app.channelChanged());
            app.FrequencyLabel = uilabel(controls,'Text','Freq:');
            app.FrequencyEdit = uieditfield(controls,'numeric', ...
                'Value',100,'Limits',[87 108], ...
                'ValueChangedFcn',@(src,~)app.tuneFrequency(src.Value));
            app.MHzLabel = uilabel(controls,'Text','MHz');
            app.FrequencySlider = uislider(tune, ...
                'Limits',[87 108],'Value',100, ...
                'MajorTicks',[87 90 92 94 96 98 100 102 104 106 108], ...
                'MinorTicks',87:0.1:108, ...
                'ValueChangedFcn',@(src,~)app.tuneFrequency(src.Value));
            steps = [-1.0 -0.1 0.1 1.0];
            labels = {'- 1.0 MHz','- 0.1 MHz','+ 0.1 MHz','+ 1.0 MHz'};
            for k = 1:4
                uibutton(tune,'push','Text',labels{k}, ...
                    'ButtonPushedFcn',app.makeTuneCallback(steps(k)));
            end
            app.StartButton = uibutton(controls,'push','Text','START', ...
                'ButtonPushedFcn',@(~,~)app.startButtonPushed());
            app.StopButton = uibutton(controls,'push','Text','STOP', ...
                'Enable','off','ButtonPushedFcn',@(~,~)app.stopButtonPushed());
            app.StatusLabel = uilabel(controls,'Text','Stopped', ...
                'FontWeight','bold');
            settings = uigridlayout(rg,[1 6]);
            settings.Layout.Row = 4; settings.Layout.Column = [1 2];
            settings.ColumnWidth = {110,145,145,145,'1x','1x'};
            settings.RowHeight = {'1x'}; settings.Padding = [10 4 10 4];
            settings.BackgroundColor = [0.14 0.20 0.29];
            lbl = uilabel(settings,'Text','RF Gain (dB)','FontWeight','bold','FontColor',[.88 .93 .98]);
            lbl.Layout.Column = 1;
            gains = [-1 1.5 4 6.5 9 11.5 14 16.5 19 21.5 24 29 34 42];
            app.GainControl = uidropdown(settings,'Items',[{'Auto'}, ...
                arrayfun(@(v)sprintf('%g dB',v),gains,'UniformOutput',false)], ...
                'ItemsData',[-999 gains],'Value',-999);
            app.GainControl.Layout.Column = 2;
            lbl = uilabel(settings,'Text','FM Bandwidth','FontWeight','bold','FontColor',[.88 .93 .98]);
            lbl.Layout.Column = 3;
            app.BandwidthControl = uidropdown(settings,'Items',{'150 kHz','180 kHz','200 kHz','240 kHz'}, ...
                'ItemsData',[150 180 200 240],'Value',240);
            app.BandwidthControl.Layout.Column = 4;
            lbl = uilabel(settings,'Text','STOP > adjust > START','FontColor',[.88 .93 .98], ...
                'HorizontalAlignment','center');
            lbl.Layout.Column = [5 6];
            app.SpectrumAxes = uiaxes(rg);
            app.SpectrumAxes.Layout.Row = 5; app.SpectrumAxes.Layout.Column = [1 2];
            title(app.SpectrumAxes,'RF Spectrum (filtered)');
            xlabel(app.SpectrumAxes,'Offset (kHz)');
            ylabel(app.SpectrumAxes,'Digital PSD (dB/Hz)');
            grid(app.SpectrumAxes,'on');
            app.AudioAxes = uiaxes(rg);
            app.AudioAxes.Layout.Row = 6; app.AudioAxes.Layout.Column = 1;
            title(app.AudioAxes,'Audio Waveform');
            xlabel(app.AudioAxes,'Time (s)');
            ylabel(app.AudioAxes,'Normalized amplitude');
            grid(app.AudioAxes,'on');
            app.ChannelWaterfallAxes = uiaxes(rg);
            app.ChannelWaterfallAxes.Layout.Row = 6; app.ChannelWaterfallAxes.Layout.Column = 2;
            app.resetChannelWaterfall();
            app.VolumeLabel = uilabel(footer,'Text','Volume');
            app.VolumeSlider = uislider(footer,'Limits',[0 1.5], ...
                'Value',0.7,'MajorTicks',[0 0.5 1 1.5], ...
                'MinorTicks',[]);
            app.InfoLabel = uilabel(footer,'Text', ...
                'Fs 2.4 MHz | FIR 160 | Audio LPF 16 kHz | Audio 48 kHz', ...
                'HorizontalAlignment','right');
            sg.RowHeight = {34,38,26,'1x','1x'};
            rg.RowHeight = {28,38,48,42,'6x','5x',42};
            app.FrequencyEdit.FontSize = 20;
            app.ScanButton.BackgroundColor = [0.118 0.243 0.533];
            app.ScanButton.FontColor = [1 1 1];
            app.StartButton.BackgroundColor = [0.12 0.48 0.32];
            app.StartButton.FontColor = [1 1 1];
            bg = [0.063 0.094 0.153];
            panel = [0.10 0.15 0.23];
            fg = [0.88 0.93 0.98];
            for g = [sg rg bar controls tune footer tg]
                g.BackgroundColor = panel;
            end
            for ax = [app.ScanAxes app.WaterfallAxes app.SpectrumAxes app.AudioAxes app.ChannelWaterfallAxes]
                ax.NextPlot = 'replacechildren';
                ax.Color = bg;
                ax.XColor = fg; ax.YColor = fg;
                ax.Title.Color = fg;
                ax.XLabel.Color = fg; ax.YLabel.Color = fg;
                ax.GridColor = [0.4 0.5 0.65];
            end
            for lbl = [app.ScanInfoLabel app.ScanStatusLabel app.MetricsLabel app.TitleLabel ...
                    app.ChannelLabel app.FrequencyLabel app.MHzLabel app.StatusLabel app.VolumeLabel app.InfoLabel]
                lbl.FontColor = fg;
            end
            app.ScanButton.BackgroundColor = [0.08 0.50 0.28];
            app.StopButton.BackgroundColor = [0.70 0.12 0.16];
            app.StopButton.FontColor = [1 1 1];
            app.CancelScanButton.BackgroundColor = [0.70 0.12 0.16];
            app.CancelScanButton.FontColor = [1 1 1];
            app.PeakTable.BackgroundColor = [0 0 0];
            tableStyle = uistyle('BackgroundColor',[0 0 0], ...
                'FontColor',[1 1 1]);
            addStyle(app.PeakTable,tableStyle);
            tablePanel.BackgroundColor = [0 0 0];
            tablePanel.ForegroundColor = [1 1 1];
            tg.BackgroundColor = [0 0 0];
            app.FrequencySlider.MinorTicks = [];
            app.UIFigure.Visible = 'on';
        end
    end

    methods (Access = public)
        function app = FM_SDR_MATLAB
            createComponents(app);
            registerApp(app,app.UIFigure);
            if nargout == 0
                clear app
            end
        end

        function delete(app)
            try
                app.stopRadio();
            catch
            end
            try
                delete(app.UIFigure);
            catch
            end
        end
    end
end
