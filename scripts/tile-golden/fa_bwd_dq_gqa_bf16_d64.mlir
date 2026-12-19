cuda_tile.module @m {
  entry @fa_bwd_dq_gqa_bf16_d64(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<bf16>>, %arg3: tile<ptr<bf16>>, %arg4: tile<ptr<f32>>, %arg5: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %2 = make_tensor_view %1, shape = [16, 128, 64], strides = [8192, 64, 1] : tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>
    %3 = make_partition_view %2 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %4, %5, %6 = get_tile_block_id : tile<i32>
    %7, %8, %9 = get_tile_block_id : tile<i32>
    %10, %11, %12 = get_tile_block_id : tile<i32>
    %13, %14 = load_view_tko weak %3[%6, %7, %11] token=%0 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x64x64xbf16>, token
    %15 = reshape %13 : tile<1x64x64xbf16> -> tile<64x64xbf16>
    %16 = assume div_by<16>, %arg3 : tile<ptr<bf16>>
    %17 = make_tensor_view %16, shape = [16, 128, 64], strides = [8192, 64, 1] : tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>
    %18 = make_partition_view %17 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %19, %20 = load_view_tko weak %18[%6, %7, %11] token=%0 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x64x64xbf16>, token
    %21 = reshape %19 : tile<1x64x64xbf16> -> tile<64x64xbf16>
    %22 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %23 = make_tensor_view %22, shape = [16, 2, 128], strides = [256, 128, 1] : tensor_view<16x2x128xf32, strides=[256, 128, 1]>
    %24 = make_partition_view %23 : partition_view<tile=(1x2x64), padding_value = zero, tensor_view<16x2x128xf32, strides=[256, 128, 1]>, dim_map=[0, 1, 2]>
    %25, %26 = load_view_tko weak %24[%6, %11, %7] token=%0 : partition_view<tile=(1x2x64), padding_value = zero, tensor_view<16x2x128xf32, strides=[256, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x2x64xf32>, token
    %27 = reshape %25 : tile<1x2x64xf32> -> tile<2x64xf32>
    %28 = constant <i32: 0> : tile<i32>
    %29 = constant <i32: 0> : tile<i32>
    %30 = extract %27[%29, %28] : tile<2x64xf32> -> tile<1x64xf32>
    %31 = reshape %30 : tile<1x64xf32> -> tile<64x1xf32>
    %32 = constant <i32: 1> : tile<i32>
    %33 = extract %27[%32, %28] : tile<2x64xf32> -> tile<1x64xf32>
    %34 = reshape %33 : tile<1x64xf32> -> tile<64x1xf32>
    %35, %36, %37 = get_tile_block_id : tile<i32>
    %38 = constant <i32: 64> : tile<i32>
    %39 = muli %35, %38 : tile<i32>
    %40 = reshape %39 : tile<i32> -> tile<1x1xi32>
    %41 = broadcast %40 : tile<1x1xi32> -> tile<64x1xi32>
    %42 = iota : tile<64xi32>
    %43 = reshape %42 : tile<64xi32> -> tile<64x1xi32>
    %44 = addi %41, %43 : tile<64x1xi32>
    %45 = iota : tile<1xi32>
    %46 = reshape %45 : tile<1xi32> -> tile<1x1xi32>
    %47 = broadcast %46 : tile<1x1xi32> -> tile<64x1xi32>
    %48 = constant <i32: 0> : tile<64x1xi32>
    %49 = muli %47, %48 : tile<64x1xi32>
    %50 = addi %44, %49 : tile<64x1xi32>
    %51 = constant <i32: 4> : tile<i32>
    %52 = constant <f32: 0.0> : tile<64x64xf32>
    %53 = constant <i32: 1> : tile<i32>
    %54 = for %55 in (%28 to %51, step %53) : tile<i32> iter_values(%56 = %52) -> (tile<64x64xf32>) {
      %57 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
      %58 = make_tensor_view %57, shape = [4, 128, 64], strides = [8192, 64, 1] : tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>
      %59 = make_partition_view %58 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
      %60 = constant <i32: 4> : tile<i32>
      %61 = divi %6, %60 signed : tile<i32>
      %62, %63 = load_view_tko weak %59[%61, %55, %11] token=%0 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x64xbf16>, token
      %64 = reshape %62 : tile<1x32x64xbf16> -> tile<32x64xbf16>
      %65 = assume div_by<16>, %arg2 : tile<ptr<bf16>>
      %66 = make_tensor_view %65, shape = [4, 128, 64], strides = [8192, 64, 1] : tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>
      %67 = make_partition_view %66 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
      %68 = constant <i32: 4> : tile<i32>
      %69 = divi %6, %68 signed : tile<i32>
      %70, %71 = load_view_tko weak %67[%69, %55, %11] token=%0 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x64xbf16>, token
      %72 = reshape %70 : tile<1x32x64xbf16> -> tile<32x64xbf16>
      %73 = permute %64 [1, 0] : tile<32x64xbf16> -> tile<64x32xbf16>
      %74 = constant <f32: 0.0> : tile<64x32xf32>
      %75 = mmaf %15, %73, %74 : tile<64x64xbf16>, tile<64x32xbf16>, tile<64x32xf32>
      %76 = constant <f32: 0.1803368777036667> : tile<64x32xf32>
      %77 = mulf %75, %76 rounding<nearest_even> : tile<64x32xf32>
      %78 = constant <i32: 32> : tile<i32>
      %79 = muli %55, %78 : tile<i32>
      %80 = reshape %79 : tile<i32> -> tile<1x1xi32>
      %81 = broadcast %80 : tile<1x1xi32> -> tile<1x32xi32>
      %82 = iota : tile<1xi32>
      %83 = reshape %82 : tile<1xi32> -> tile<1x1xi32>
      %84 = broadcast %83 : tile<1x1xi32> -> tile<1x32xi32>
      %85 = constant <i32: 0> : tile<1x32xi32>
      %86 = muli %84, %85 : tile<1x32xi32>
      %87 = addi %81, %86 : tile<1x32xi32>
      %88 = iota : tile<32xi32>
      %89 = reshape %88 : tile<32xi32> -> tile<1x32xi32>
      %90 = addi %87, %89 : tile<1x32xi32>
      %91 = constant <i32: 128> : tile<1x32xi32>
      %92 = cmpi less_than %90, %91, signed : tile<1x32xi32> -> tile<1x32xi1>
      %93 = constant <f32: -Infinity> : tile<64x32xf32>
      %94 = broadcast %92 : tile<1x32xi1> -> tile<64x32xi1>
      %95 = select %94, %77, %93 : tile<64x32xi1>, tile<64x32xf32>
      %96 = broadcast %31 : tile<64x1xf32> -> tile<64x32xf32>
      %97 = subf %95, %96 rounding<nearest_even> : tile<64x32xf32>
      %98 = exp2 %97 flush_to_zero : tile<64x32xf32>
      %99 = permute %72 [1, 0] : tile<32x64xbf16> -> tile<64x32xbf16>
      %100 = constant <f32: 0.0> : tile<64x32xf32>
      %101 = mmaf %21, %99, %100 : tile<64x64xbf16>, tile<64x32xbf16>, tile<64x32xf32>
      %102 = broadcast %34 : tile<64x1xf32> -> tile<64x32xf32>
      %103 = subf %101, %102 rounding<nearest_even> : tile<64x32xf32>
      %104 = mulf %98, %103 rounding<nearest_even> : tile<64x32xf32>
      %105 = ftof %104 rounding<nearest_even> : tile<64x32xf32> -> tile<64x32xbf16>
      %106 = mmaf %105, %64, %56 : tile<64x32xbf16>, tile<32x64xbf16>, tile<64x64xf32>
      continue %106 : tile<64x64xf32>
    }
    %107 = constant <f32: 0.125> : tile<64x64xf32>
    %108 = mulf %54, %107 rounding<nearest_even> : tile<64x64xf32>
    %109 = ftof %108 rounding<nearest_even> : tile<64x64xf32> -> tile<64x64xbf16>
    %110 = reshape %109 : tile<64x64xbf16> -> tile<1x64x64xbf16>
    %111 = assume div_by<16>, %arg5 : tile<ptr<bf16>>
    %112 = make_tensor_view %111, shape = [16, 128, 64], strides = [8192, 64, 1] : tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>
    %113 = make_partition_view %112 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %114 = store_view_tko weak %110, %113[%6, %7, %11] token=%0 : tile<1x64x64xbf16>, partition_view<tile=(1x64x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    return
  }
}
